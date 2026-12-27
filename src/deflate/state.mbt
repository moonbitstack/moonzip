///|
/// Decode symbols until the buffer runs short or the block ends.
///
/// This is one arm of `decode` lifted into its own loop, and the reason is the
/// dispatch it saves: a literal costs one table lookup, and taking it through the
/// stage machine means testing the stage and the buffer guard again for every byte
/// of output. Here the guard is paid once per symbol rather than twice, and the
/// stage is tested only when something might have changed it.
///
/// Everything the loop reads between symbols is a local: the bit state, the two
/// code tables, the output cursor. A field is a load through a pointer this loop's
/// own stores may in principle have changed, so the compiler has to reload it after
/// every byte written — and a per-symbol chain of dependent loads is most of what a
/// decoder's inner loop can lose to.
fn Reader::codes(self : Reader) -> Unit raise @moonzip.Refused {
  let mut out = self.out
  let mut olen = self.produced
  let mut cap = out.length()
  let at_end = self.at_end
  let lit = self.lit
  let dist = self.dist
  let lit_fast = lit.fast
  let lit_sub = lit.sub
  let dist_fast = dist.fast
  let dist_sub = dist.sub
  let br = self.br
  let buf = br.buf
  let n = buf.length()
  let limit = self.limit
  let wlimit = self.window
  let kept = self.history.length()
  let mut pos = br.pos
  let mut acc = br.acc
  let mut held = br.held
  let mut have = kept + olen
  let mut running = true
  while running && (at_end || n - pos >= 8) {
    // Eight bytes at a time. One unaligned load leaves the accumulator holding a
    // code of any width plus the extra bits that follow it, so a symbol costs a
    // shift and a lookup rather than a refill per field.
    if held < 56 && n - pos >= 8 {
      let word = buf.unsafe_read_uint64_le(pos)
      let take = (63 - held) >> 3
      let after = held + take * 8
      acc = (acc | (word << held)) & ((1UL << after) - 1UL)
      pos += take
      held = after
    }
    let entry = if held >= FAST_BITS {
      lit_fast.unsafe_get(acc.to_int() & FAST_MASK)
    } else {
      -1
    }
    let mut sym = entry >> 4
    let mut known = entry >= 0
    if known {
      let width = entry & 0xF
      acc = acc >> width
      held -= width
    } else if entry < -1 && held >= 15 {
      // A code the look-ahead only begins: its tail decides which one it is.
      let tail = lit_sub.unsafe_get(
        -entry - 2 + ((acc.to_int() >> FAST_BITS) & (SUB_SIZE - 1)),
      )
      if tail >= 0 {
        let width = tail & 0xF
        acc = acc >> width
        held -= width
        sym = tail >> 4
        known = true
      }
    }
    if !known {
      // A code longer than the look-ahead, or an accumulator holding fewer bits
      // than one. Rare enough that the call and the state hand-off are cheaper
      // than keeping a second table for it.
      br.pos = pos
      br.acc = acc
      br.held = held
      sym = lit.sym(br)
      pos = br.pos
      acc = br.acc
      held = br.held
      if sym < 0 {
        raise @moonzip.Truncated(at=pos)
      }
    }
    if sym < 256 {
      // The common case, and the one this loop exists for: with no limit there
      // is nothing to check, and the check costs a call per output byte.
      if limit < 0 {
        if olen >= cap {
          self.produced = olen
          self.grow(1)
          out = self.out
          cap = out.length()
        }
        out.unsafe_set(olen, sym.to_byte())
        olen = olen + 1
      } else {
        // The slow path counts against the limit and so goes through the reader,
        // whose output cursor is the field: hand the local one over first.
        br.pos = pos
        br.acc = acc
        br.held = held
        self.produced = olen
        self.push_out(sym.to_byte())
        olen = self.produced
        pos = br.pos
        acc = br.acc
        held = br.held
      }
      have += 1
    } else if sym == 256 {
      running = false
      self.stage = if self.final_block { Done } else { Header }
    } else {
      let index = sym - 257
      if index >= 29 {
        br.pos = pos
        raise @moonzip.Code(at=pos)
      }
      let info = length_info.unsafe_get(index)
      let need = info & 31
      // No branch on `need`: a field with no extra bits masks off nothing and
      // shifts by zero, which is cheaper than a prediction this loop cannot make.
      let len = if held >= need {
        let value = (info >> 5) + (acc.to_int() & ((1 << need) - 1))
        acc = acc >> need
        held -= need
        value
      } else {
        br.pos = pos
        br.acc = acc
        br.held = held
        let extra = br.take(need)
        if extra < 0 {
          raise @moonzip.Truncated(at=br.at())
        }
        pos = br.pos
        acc = br.acc
        held = br.held
        (info >> 5) + extra
      }
      let dentry = if held >= FAST_BITS {
        dist_fast.unsafe_get(acc.to_int() & FAST_MASK)
      } else {
        -1
      }
      let mut dcode = dentry >> 4
      let mut dknown = dentry >= 0
      if dknown {
        let width = dentry & 0xF
        acc = acc >> width
        held -= width
      } else if dentry < -1 && held >= 15 {
        let tail = dist_sub.unsafe_get(
          -dentry - 2 + ((acc.to_int() >> FAST_BITS) & (SUB_SIZE - 1)),
        )
        if tail >= 0 {
          let width = tail & 0xF
          acc = acc >> width
          held -= width
          dcode = tail >> 4
          dknown = true
        }
      }
      if !dknown {
        br.pos = pos
        br.acc = acc
        br.held = held
        dcode = dist.sym(br)
        pos = br.pos
        acc = br.acc
        held = br.held
        if dcode < 0 {
          raise @moonzip.Truncated(at=pos)
        }
      }
      if dcode >= 30 {
        br.pos = pos
        raise @moonzip.Code(at=pos)
      }
      let dinfo = distance_info.unsafe_get(dcode)
      let dneed = dinfo & 31
      let mut back = dinfo >> 5
      if held >= dneed {
        back += acc.to_int() & ((1 << dneed) - 1)
        acc = acc >> dneed
        held -= dneed
      } else {
        br.pos = pos
        br.acc = acc
        br.held = held
        let extra = br.take(dneed)
        if extra < 0 {
          raise @moonzip.Truncated(at=br.at())
        }
        pos = br.pos
        acc = br.acc
        held = br.held
        back += extra
      }
      // One measurement of how much has been produced, used for all three
      // questions the copy asks: is the distance in range, where does the copy
      // start, and would it run past the limit.
      if back > wlimit {
        br.pos = pos
        raise @moonzip.Distance(at=pos)
      }
      if back > have {
        br.pos = pos
        raise @moonzip.Distance(at=pos)
      }
      let start = have - back
      if (limit < 0 || have + len <= limit) && start >= kept {
        let base = start - kept
        if olen + len > cap {
          self.produced = olen
          self.grow(len)
          out = self.out
          cap = out.length()
        }
        // A match that does not overlap itself is a block copy, and taking it in
        // one go is most of what a long match costs here. A shorter one, or one
        // that repeats a pattern shorter than eight bytes, is copied a byte at a
        // time because the bytes it copies are the ones it is writing.
        if back >= len && len >= 16 {
          out.unsafe_blit(olen, out, base, len)
        } else {
          for k in 0..<len {
            out.unsafe_set(olen + k, out.unsafe_get(base + k))
          }
        }
        olen = olen + len
        have += len
      } else {
        br.pos = pos
        br.acc = acc
        br.held = held
        self.produced = olen
        let mut k = 0
        while k < len {
          self.push_out(self.byte_at(start + k))
          k += 1
        }
        olen = self.produced
        pos = br.pos
        acc = br.acc
        held = br.held
        have += len
      }
    }
  }
  br.pos = pos
  br.acc = acc
  br.held = held
  self.produced = olen
}

///|
/// One width of the dynamic table: the literal/length widths come first, then
/// the distance widths.
fn Reader::width_at(self : Reader, i : Int32) -> Int32 {
  if i < self.nlit {
    self.lit_widths[i]
  } else {
    self.dist_widths[i - self.nlit]
  }
}

///|
/// Put one width where it belongs and step along.
fn Reader::put_width(self : Reader, width : Int32) -> Unit {
  if self.at < self.nlit {
    self.lit_widths[self.at] = width
  } else {
    self.dist_widths[self.at - self.nlit] = width
  }
  self.at += 1
}
