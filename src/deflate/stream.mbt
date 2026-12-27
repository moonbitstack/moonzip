///|
/// The decode loop, which runs as far as the buffered input allows.
///
/// Every step is finished or not started: a step never consumes half of itself
/// and waits. The buffer guard at the top is what makes that true — eight
/// bytes cover the widest thing a step reads, which is a match at fifteen bits
/// of length code, five of extra length, five of distance code and thirteen of
/// extra distance. With fewer than eight bytes buffered and the stream not
/// declared over, the loop stops and waits for the next push.
fn Reader::decode(self : Reader) -> Unit raise @moonzip.Refused {
  while true {
    if self.stage is Done {
      return
    }
    if !self.at_end && self.br.remaining() < 8 {
      return
    }
    match self.stage {
      Header =>
        match self.br.bits(3) {
          None => raise @moonzip.Truncated(at=self.br.at())
          Some(head) => {
            self.final_block = (head & 1) == 1
            match head >> 1 {
              0 => {
                self.br.align()
                self.stored_left = -1
                self.stage = Stored
              }
              1 => {
                self.lit = fixed_litlen
                self.dist = fixed_dist
                self.stage = Compressed
              }
              2 => {
                self.at = 0
                self.stage = Tables
              }
              _ =>
                raise @moonzip.Header(
                  at=self.br.at(),
                  what="a block type DEFLATE does not define",
                )
            }
          }
        }
      Tables => {
        // HLIT, HDIST, HCLEN: how many codes of each kind this block carries.
        let nlit = match self.br.bits(5) {
          None => raise @moonzip.Truncated(at=self.br.at())
          Some(v) => v
        }
        let ndist = match self.br.bits(5) {
          None => raise @moonzip.Truncated(at=self.br.at())
          Some(v) => v
        }
        let ncode = match self.br.bits(4) {
          None => raise @moonzip.Truncated(at=self.br.at())
          Some(v) => v
        }
        self.nlit = nlit + 257
        self.ndist = ndist + 1
        self.nwidths = ncode + 4
        // Fresh widths: a stream may carry any number of dynamic blocks, and
        // each declares its own tables from nothing.
        self.widths = FixedArray::make(19, 0)
        self.lit_widths = FixedArray::make(self.nlit, 0)
        self.dist_widths = FixedArray::make(self.ndist, 0)
        self.at = 0
        self.stage = TableWidths
      }
      TableWidths =>
        // The nineteen code-length widths, three bits each, in the order that
        // puts the ones most likely to be zero last.
        if self.at >= self.nwidths {
          self.code_len = Huffman::of(self.widths, 19)
          self.at = 0
          self.stage = TableBody
        } else {
          match self.br.bits(3) {
            None => raise @moonzip.Truncated(at=self.br.at())
            Some(width) => {
              self.widths[length_order[self.at]] = width
              self.at += 1
            }
          }
        }
      TableBody =>
        // The widths of the two alphabets, run-length coded under the
        // nineteen-symbol code: a width, or a repeat of the previous one, or a
        // run of zeros.
        if self.at >= self.nlit + self.ndist {
          self.lit = Huffman::of(self.lit_widths, self.nlit)
          self.dist = Huffman::of(self.dist_widths, self.ndist)
          self.stage = Compressed
        } else {
          let sym = self.code_len.sym(self.br)
          if sym < 0 {
            raise @moonzip.Truncated(at=self.br.at())
          }
          if sym < 16 {
            self.put_width(sym)
          } else {
            let (repeat, value) = match sym {
              16 => {
                if self.at == 0 {
                  raise @moonzip.Code(at=self.br.at())
                }
                let extra = match self.br.bits(2) {
                  None => raise @moonzip.Truncated(at=self.br.at())
                  Some(v) => v
                }
                (3 + extra, self.width_at(self.at - 1))
              }
              17 => {
                let extra = match self.br.bits(3) {
                  None => raise @moonzip.Truncated(at=self.br.at())
                  Some(v) => v
                }
                (3 + extra, 0)
              }
              _ => {
                let extra = match self.br.bits(7) {
                  None => raise @moonzip.Truncated(at=self.br.at())
                  Some(v) => v
                }
                (11 + extra, 0)
              }
            }
            if self.at + repeat > self.nlit + self.ndist {
              raise @moonzip.Code(at=self.br.at())
            }
            for _ in 0..<repeat {
              self.put_width(value)
            }
          }
        }
      Stored => {
        if self.stored_left < 0 {
          // The length and its complement have not been read yet.
          if self.br.remaining() < 4 {
            raise @moonzip.Truncated(at=self.br.at())
          }
          let len = match self.br.bits(16) {
            None => raise @moonzip.Truncated(at=self.br.at())
            Some(v) => v
          }
          let nlen = match self.br.bits(16) {
            None => raise @moonzip.Truncated(at=self.br.at())
            Some(v) => v
          }
          if len != (nlen ^ 0xFFFF) {
            raise @moonzip.Header(
              at=self.br.at(),
              what="a stored block's length and its complement disagree",
            )
          }
          self.stored_left = len
          self.stored_empty = len == 0
        }
        self.grow(self.stored_left)
        let took = self.br.take_bytes(self.out, self.produced, self.stored_left)
        self.produced = self.produced + took
        if self.limit >= 0 && self.total() > self.limit {
          raise @moonzip.Exceeded(limit=self.limit)
        }
        self.stored_left -= took
        if took == 0 && self.stored_left > 0 {
          // At a byte boundary with nothing buffered and no more coming.
          raise @moonzip.Truncated(at=self.br.at())
        }
        if self.stored_left == 0 {
          if self.final_block {
            self.stage = Done
          } else {
            self.stage = Header
            if self.boundary && self.stored_empty {
              // The empty stored block a `Z_SYNC_FLUSH` ends a message with. The
              // stream continues after it, but this message does not.
              self.synced = true
              return
            }
          }
        }
      }
      Compressed => self.codes()
      Done => ()
    }
  }
}
