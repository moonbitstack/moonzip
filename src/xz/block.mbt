///|
pub fn Reader::push(
  self : Reader,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  for b in data {
    self.pending.push(b)
  }
  let out : Array[Byte] = []
  let mut used = 0
  while true {
    let view = Bytes::from_array(self.pending)[:]
    let left = view.length() - used
    if self.stage == 0 {
      if left < 12 {
        break
      }
      for i in 0..<6 {
        if view[used + i] != [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00][i].to_byte() {
          raise @moonzip.Header(at=used, what="not an xz stream")
        }
      }
      let want = read32(view, used + 8)
      let got = @moonzip.crc32(view[used + 6:used + 8])
      if got != want {
        raise @moonzip.Checksum(want~, got~)
      }
      self.check = view[used + 7].to_int() & 0x0F
      used += 12
      self.stage = 1
      continue
    }
    if self.stage == 1 {
      if left < 2 {
        break
      }
      if view[used] == b'\x00' {
        self.stage = 4
        continue
      }
      let header_size = (view[used].to_int() + 1) * 4
      if left < header_size {
        break
      }
      let header = view[used:used + header_size]
      let want = read32(header, header_size - 4)
      let got = @moonzip.crc32(header[0:header_size - 4])
      if got != want {
        raise @moonzip.Checksum(want~, got~)
      }
      let block_flags = header[1].to_int()
      if (block_flags & 0x03) != 0 {
        raise @moonzip.Header(at=used, what="a block with more than one filter")
      }
      let mut cursor = 2
      let filter = match get_varint(header, cursor) {
        Some(pair) => {
          cursor = pair.1
          pair.0
        }
        None => raise @moonzip.Truncated(at=used)
      }
      if filter != 0x21L {
        raise @moonzip.Header(
          at=used,
          what="a filter that is not LZMA2, and no other filter is implemented",
        )
      }
      let _ = match get_varint(header, cursor) {
        Some(pair) => cursor = pair.1
        None => raise @moonzip.Truncated(at=used)
      }
      if cursor < header_size - 4 {
        self.dict = @lzma.decoded_dict(header[cursor].to_int())
        cursor += 1
      } else {
        self.dict = 1 << 23
      }
      let _ = cursor
      self.crc32 = @moonzip.Crc::new()
      self.crc64 = Crc64::new()
      used += header_size
      self.stage = 2
      continue
    }
    if self.stage == 2 {
      if left < 1 {
        break
      }
      let control = view[used].to_int()
      if control == 0 {
        used += 1
        self.stage = 3
        continue
      }
      if control == 1 || control == 2 {
        if left < 3 {
          break
        }
        let size = ((view[used + 1].to_int() << 8) | view[used + 2].to_int()) +
          1
        if left < 3 + size {
          break
        }
        let body = view[used + 3:used + 3 + size]
        if control == 1 {
          self.decoder.reset()
        }
        self.decoder.append(body)
        let made = body.to_owned()
        self.sum(made[:])
        for b in made {
          out.push(b)
        }
        used += 3 + size
        self.decoder.trim(self.dict)
        continue
      }
      if control < 0x80 {
        raise @moonzip.Header(
          at=used,
          what="an LZMA2 chunk header the format does not define",
        )
      }
      if left < 5 {
        break
      }
      let reset = (control >> 5) & 0x03
      let unpacked = (
          ((control & 0x1F) << 16) |
          (view[used + 1].to_int() << 8) |
          view[used + 2].to_int()
        ) +
        1
      let packed = ((view[used + 3].to_int() << 8) | view[used + 4].to_int()) +
        1
      let extra = if reset >= 2 { 1 } else { 0 }
      if left < 5 + extra + packed {
        break
      }
      if reset >= 2 {
        self.decoder.properties(view[used + 5].to_int())
      }
      if reset >= 1 {
        self.decoder.reset()
      }
      let at = used + 5 + extra
      let mark = self.decoder.length()
      self.decoder.feed(view[at:at + packed], unpacked) |> ignore
      let made = self.decoder.since(mark)
      if made.length() != unpacked {
        raise @moonzip.Length(
          want=unpacked.reinterpret_as_uint(),
          got=made.length(),
        )
      }
      self.sum(made[:])
      for b in made {
        out.push(b)
      }
      used = at + packed
      self.decoder.trim(self.dict)
      continue
    }
    if self.stage == 3 {
      // The block's padding is measured from the start of the block header, which
      // is why the reader counts the whole stream rather than the block.
      let here = (self.position + used.to_int64()).to_int() % 4
      if here != 0 {
        if left < 4 - here {
          break
        }
        for i in 0..<(4 - here) {
          if view[used + i] != b'\x00' {
            raise @moonzip.Header(
              at=used + i,
              what="a padding byte that is not zero",
            )
          }
        }
        used += 4 - here
        continue
      }
      let stamp = size_of(self.check)
      if left < stamp {
        break
      }
      let want = view[used:used + stamp]
      let got = match self.check {
        1 => {
          let sum = self.crc32.finish()
          let bytes : Array[Byte] = []
          for i in 0..<4 {
            bytes.push(((sum >> (i * 8)) & 0xFFU).to_byte())
          }
          Bytes::from_array(bytes)
        }
        4 => {
          let mut sum = self.crc64.finish()
          let bytes : Array[Byte] = []
          for _ in 0..<8 {
            bytes.push((sum & 0xFFUL).to_int().to_byte())
            sum = sum / 256UL
          }
          Bytes::from_array(bytes)
        }
        _ => b""
      }
      if got.length() > 0 {
        for i in 0..<stamp {
          if want[i] != got[i] {
            raise @moonzip.Checksum(want=read32(want, 0), got=read32(got, 0))
          }
        }
      }
      used += stamp
      self.stage = 1
      continue
    }
    if self.stage == 4 {
      if left < 1 {
        break
      }
      // The index is a run of variable-length numbers, then padding to the
      // four-byte boundary its own CRC sits on.
      let index : Array[Byte] = []
      index.push(view[used])
      let mut cursor = 1
      let count = match get_varint(view[used + cursor:], 0) {
        Some(pair) => {
          cursor += pair.1
          pair.0
        }
        None => break
      }
      let mut ok = true
      for _ in 0..<count.to_int() {
        for _ in 0..<2 {
          match get_varint(view[used + cursor:], 0) {
            Some(pair) => cursor += pair.1
            None => ok = false
          }
        }
      }
      if !ok {
        break
      }
      while (cursor + 4) % 4 != 0 {
        cursor += 1
      }
      if left < cursor + 4 {
        break
      }
      for i in 1..<cursor {
        index.push(view[used + i])
      }
      let want = read32(view, used + cursor)
      let got = crc_of_array(index)
      if want != got {
        raise @moonzip.Checksum(want~, got~)
      }
      self.index_size = cursor + 4
      used += cursor + 4
      self.stage = 5
      continue
    }
    if self.stage == 5 {
      if left < 12 {
        break
      }
      let want = read32(view, used)
      let got = @moonzip.crc32(view[used + 4:used + 10])
      if want != got {
        raise @moonzip.Checksum(want~, got~)
      }
      if view[used + 10] != b'Y' || view[used + 11] != b'Z' {
        raise @moonzip.Header(
          at=used + 10,
          what="no stream footer, so the file is not whole",
        )
      }
      let backwards = read32(view, used + 4).reinterpret_as_int()
      if (backwards + 1) * 4 != self.index_size {
        raise @moonzip.Header(
          at=used + 4,
          what="a footer that does not point at the index",
        )
      }
      used += 12
      self.stage = 6
      continue
    }
    break
  }
  self.drop(used)
  Bytes::from_array(out)
}

///|
/// Fold a chunk's bytes into the block's check, and count them.
fn Reader::sum(self : Reader, made : BytesView) -> Unit {
  self.total += made.length()
  match self.check {
    1 => self.crc32.push(made)
    4 => self.crc64.push(made)
    _ => ()
  }
}

///|
pub fn Reader::finish(self : Reader) -> Bytes raise @moonzip.Refused {
  let tail = self.push(b"")
  if self.stage != 6 || self.pending.length() > 0 {
    raise @moonzip.Truncated(at=self.pending.length())
  }
  if self.limit >= 0 && self.total > self.limit {
    raise @moonzip.Exceeded(limit=self.limit)
  }
  tail
}
