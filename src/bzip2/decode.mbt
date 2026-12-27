// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// A field that has to be there, or the stream is short.
///
/// Running out of bytes is reported as `Truncated` rather than as a private
/// error, because a decoder being fed a stream a piece at a time cannot tell the
/// two apart — and should not pretend to. The reader keeps its position and asks
/// again when it has more; the one-shot reader passes the error on.
fn need(bits : Bits, n : Int32) -> Int32 raise @moonzip.Refused {
  match bits.take(n) {
    Some(value) => value
    None => raise @moonzip.Truncated(at=bits.used())
  }
}

///|
/// The three arrays `BZ2_hbCreateDecodeTables` builds, and nothing else.
///
/// bzip2 sends code *lengths* and derives the codes, so the decoder's table is
/// three integers per length band: where the symbols of that length start, the
/// highest code of that length, and the symbols themselves in canonical order.
/// Decoding is then a loop that reads one bit at a time until the code fits under
/// `limit` — no lookup table, because there is no byte alignment to build one
/// against.
priv struct Codes {
  perm : Array[Int32]
  base : Array[Int32]
  limit : Array[Int32]
  min_len : Int32
}

///|
fn Codes::build(lengths : Array[Int32], alpha : Int32) -> Codes {
  let mut min_len = 32
  let mut max_len = 0
  for i in 0..<alpha {
    if lengths[i] > max_len {
      max_len = lengths[i]
    }
    if lengths[i] < min_len {
      min_len = lengths[i]
    }
  }
  let perm : Array[Int32] = []
  for len in min_len..<=max_len {
    for symbol in 0..<alpha {
      if lengths[symbol] == len {
        perm.push(symbol)
      }
    }
  }
  // One more slot than the longest code, because `base[length + 1]` is written
  // before the prefix sum runs and the last length needs a slot to overflow into.
  let base = Array::make(24, 0)
  let limit = Array::make(24, 0)
  for i in 0..<alpha {
    base[lengths[i] + 1] += 1
  }
  for i in 1..<24 {
    base[i] += base[i - 1]
  }
  let mut vec = 0
  for i in min_len..<=max_len {
    vec += base[i + 1] - base[i]
    limit[i] = vec - 1
    vec = vec << 1
  }
  for i in (min_len + 1)..<=max_len {
    base[i] = ((limit[i - 1] + 1) << 1) - base[i]
  }
  { perm, base, limit, min_len, }
}

///|
fn Codes::read(self : Codes, bits : Bits) -> Int32 raise @moonzip.Refused {
  let mut len = self.min_len
  let mut code = need(bits, len)
  while code > self.limit[len] {
    len += 1
    if len > 20 {
      // Twenty is the longest code the format allows, so anything past it is a
      // table that does not add up rather than a stream that ends here.
      return -1
    }
    code = (code << 1) | need(bits, 1)
  }
  let at = code - self.base[len]
  if at < 0 || at >= self.perm.length() {
    return -1
  }
  self.perm[at]
}

///|
/// Which table the next symbol comes from.
///
/// A selector covers fifty symbols, and the table changes when the count runs
/// out rather than when a byte is produced — counting bytes here is the mistake
/// that decodes the first fifty symbols correctly and everything after them as
/// noise.
priv struct Fetcher {
  tables : Array[Codes]
  selectors : Array[Int32]
  mut group_no : Int32
  mut group_pos : Int32
  mut group : Int32
}

///|
fn Fetcher::new(tables : Array[Codes], selectors : Array[Int32]) -> Fetcher {
  { tables, selectors, group_no: -1, group_pos: 0, group: 0, }
}

///|
fn Fetcher::next(self : Fetcher, bits : Bits) -> Int32 raise @moonzip.Refused {
  if self.group_pos == 0 {
    self.group_no += 1
    if self.group_no >= self.selectors.length() {
      // The block said how many selectors it has; running past them is a table
      // that does not describe the data, not a stream that ends here.
      raise @moonzip.Code(at=bits.used())
    }
    self.group_pos = 50
    self.group = self.selectors[self.group_no]
  }
  self.group_pos -= 1
  self.tables[self.group].read(bits)
}
