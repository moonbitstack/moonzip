// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// RFC 8878 §5 Zstandard dictionary support and FastCover-style dictionary trainer.
///
/// Supports both raw content dictionaries and formatted dictionaries carrying
/// the standard magic (`0xEC30A437`), 32-bit `Dictionary_ID`, and repeat offsets.
let zstd_dict_magic : UInt32 = 0xEC30A437U

///|
/// A parsed or trained Zstandard dictionary.
pub struct Dict {
  id : UInt32
  content : Bytes
  raw_bytes : Bytes
  offsets : Array[Int32]
}

///|
/// Parse a formatted RFC 8878 Zstandard dictionary (magic `0xEC30A437`) or fall
/// back to treating the bytes as a raw content dictionary.
pub fn Dict::parse(data : BytesView) -> Dict raise @moonzip.Refused {
  if data.length() >= 8 && read32(data, 0) == zstd_dict_magic {
    let id = read32(data, 4)
    if id == 0U {
      raise @moonzip.Header(at=4, what="zstd dictionary id must be non-zero")
    }
    return {
      id,
      content: data[8:data.length()].to_owned(),
      raw_bytes: data.to_owned(),
      offsets: [1, 4, 8],
    }
  }
  Dict::raw(data)
}

///|
/// Build a raw content-only dictionary with optional `id`.
pub fn Dict::raw(data : BytesView, id~ : UInt32 = 0U) -> Dict {
  let b = data.to_owned()
  { id, content: b, raw_bytes: b, offsets: [1, 4, 8], }
}

///|
/// Dictionary identifier (0 for raw unnamed dictionaries).
pub fn Dict::id(self : Dict) -> UInt32 {
  self.id
}

///|
/// Dictionary content bytes used as the sliding window prefix.
pub fn Dict::content(self : Dict) -> Bytes {
  self.content
}

///|
/// Serialize the dictionary in RFC 8878 formatted container form with magic and ID.
pub fn Dict::encode(self : Dict) -> Bytes {
  let id = if self.id == 0U { 1U } else { self.id }
  let out : Array[Byte] = []
  put32_le(out, zstd_dict_magic)
  put32_le(out, id)
  for b in self.content {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
/// Train a compact Zstandard dictionary from representative `samples` using
/// frequency-scored d-mer selection (FastCover-style).
pub fn train_dict(
  samples : ArrayView[BytesView],
  max_size~ : Int32 = 32768,
) -> Dict {
  let cap = if max_size < 256 { 256 } else { max_size }
  let d = 8
  let counts : Map[UInt64, Int32] = Map([])
  for s in samples {
    if s.length() < d {
      continue
    }
    let mut at = 0
    while at + d <= s.length() {
      let mut key = 0UL
      for i in 0..<d {
        key = (key << 8) | s[at + i].to_uint64()
      }
      let cur = match counts.get(key) {
        Some(c) => c
        None => 0
      }
      counts[key] = cur + 1
      at += 1
    }
  }
  // Collect candidate chunks scored by total d-mer frequency.
  let seg_len = 64
  let scored : Array[(Int32, Bytes)] = []
  for s in samples {
    if s.length() < d {
      continue
    }
    let mut at = 0
    while at < s.length() {
      let stop = if s.length() - at < seg_len {
        s.length()
      } else {
        at + seg_len
      }
      if stop - at >= d {
        let mut score = 0
        let mut p = at
        while p + d <= stop {
          let mut key = 0UL
          for i in 0..<d {
            key = (key << 8) | s[p + i].to_uint64()
          }
          match counts.get(key) {
            Some(c) => if c > 1 { score += c }
            None => ()
          }
          p += 1
        }
        if score > 0 {
          scored.push((score, s[at:stop].to_owned()))
        }
      }
      at = stop
    }
  }
  scored.sort_by(fn(a, b) { b.0.compare(a.0) })
  let content : Array[Byte] = []
  for item in scored {
    if content.length() + item.1.length() > cap {
      let rem = cap - content.length()
      for i in 0..<rem {
        content.push(item.1[i])
      }
      break
    }
    for b in item.1 {
      content.push(b)
    }
  }
  // If samples had no repeated d-mers, fall back to concatenating tails.
  if content.length() == 0 {
    for s in samples {
      for b in s {
        if content.length() >= cap {
          break
        }
        content.push(b)
      }
    }
  }
  let bytes = Bytes::from_array(content)
  let raw_id = @moonzip.xxh32(bytes[:], seed=0x5A544431U)
  let id = if raw_id == 0U { 1U } else { raw_id }
  { id, content: bytes, raw_bytes: bytes, offsets: [1, 4, 8], }
}

///|
fn put32_le(out : Array[Byte], v : UInt32) -> Unit {
  out.push((v & 0xFFU).to_byte())
  out.push(((v >> 8) & 0xFFU).to_byte())
  out.push(((v >> 16) & 0xFFU).to_byte())
  out.push(((v >> 24) & 0xFFU).to_byte())
}
