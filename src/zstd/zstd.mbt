// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The four-byte magic, little-endian: `0xFD2FB528`.
let magic : FixedArray[Int32] = [0x28, 0xB5, 0x2F, 0xFD]

///|
/// Literal length codes 16 and up carry extra bits; below that the code *is* the
/// length.
let literals_base : FixedArray[Int32] = [
  16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096, 8192,
  16384, 32768, 65536,
]

///|
let literals_extra : FixedArray[Int32] = [
  1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
]

///|
/// Match lengths start at three, which is why the first thirty-two codes need no
/// table at all.
let match_base : FixedArray[Int32] = [
  35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051, 4099, 8195,
  16387, 32771, 65539,
]

///|
let match_extra : FixedArray[Int32] = [
  1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
]

///|
/// A frame in progress: what the blocks so far have produced, and the state that
/// carries between blocks.
///
/// The three repeat offsets and the four decoding tables are the whole of the
/// cross-block state in zstd, which is why a block cannot be decoded alone.
priv struct Frame {
  mut out : Array[Byte]
  window : Int32
  repeats : Array[Int32]
  mut literals_tree : Tree?
  mut ll_table : Table?
  mut of_table : Table?
  mut ml_table : Table?
}

///|
/// Decompress a zstd frame.
///
/// ```moonbit nocheck
/// let plain = @zstd.unzstd(packed[:])
/// ```
pub fn unzstd(data : BytesView, limit? : Int32) -> Bytes raise @moonzip.Refused {
  let bound = match limit {
    Some(n) => n
    None => -1
  }
  let out : Array[Byte] = []
  let mut at = 0
  // Concatenated frames are legal, and so are skippable ones, so this is a loop
  // rather than a single frame.
  while at < data.length() {
    if data.length() - at < 4 {
      raise @moonzip.Truncated(at~)
    }
    let tag = read32(data, at)
    if tag >= 0x184D2A50U && tag <= 0x184D2A5FU {
      // A skippable frame: a user-data blob. Step over it.
      if at + 8 > data.length() {
        raise @moonzip.Truncated(at~)
      }
      let size = read32(data, at + 4).reinterpret_as_int()
      if size < 0 || at + 8 + size > data.length() {
        raise @moonzip.Truncated(at~)
      }
      at = at + 8 + size
      continue
    }
    if tag != 0xFD2FB528U {
      raise @moonzip.Header(at~, what="this is not a zstd frame")
    }
    let made = one_frame(data, at + 4, bound)
    at = made.1
    for b in made.0 {
      out.push(b)
    }
    if bound >= 0 && out.length() > bound {
      raise @moonzip.Exceeded(limit=bound)
    }
  }
  Bytes::from_array(out)
}

///|
fn read32(data : BytesView, at : Int32) -> UInt32 {
  data[at].to_uint() |
  (data[at + 1].to_uint() << 8) |
  (data[at + 2].to_uint() << 16) |
  (data[at + 3].to_uint() << 24)
}

///|
/// One frame, from just after its magic. Returns the output and where it ended.
fn one_frame(
  data : BytesView,
  start : Int32,
  limit : Int32,
) -> (Bytes, Int32) raise @moonzip.Refused {
  let mut at = start
  if at >= data.length() {
    raise @moonzip.Truncated(at~)
  }
  let descriptor = data[at].to_int()
  at += 1
  if (descriptor & 0x08) != 0 {
    raise @moonzip.Header(at=start, what="a reserved bit that must be zero")
  }
  let fcs_flag = descriptor >> 6
  let single_segment = (descriptor & 0x20) != 0
  let checksum = (descriptor & 0x04) != 0
  let dict_flag = descriptor & 0x03
  let mut window = 0
  if !single_segment {
    if at >= data.length() {
      raise @moonzip.Truncated(at~)
    }
    let byte = data[at].to_int()
    at += 1
    let exponent = byte >> 3
    let mantissa = byte & 7
    let base = 1 << (10 + exponent)
    window = base + base / 8 * mantissa
  }
  let dict_size = match dict_flag {
    0 => 0
    1 => 1
    2 => 2
    _ => 4
  }
  for _ in 0..<dict_size {
    if at >= data.length() {
      raise @moonzip.Truncated(at~)
    }
    // A dictionary needs bytes this package does not have; a frame that names one
    // cannot be decoded correctly without it, so saying so is the honest answer.
    if data[at].to_int() != 0 {
      raise @moonzip.Header(
        at~,
        what="a frame that needs a dictionary, which this package cannot supply",
      )
    }
    at += 1
  }
  let fcs_size = match fcs_flag {
    0 => if single_segment { 1 } else { 0 }
    1 => 2
    2 => 4
    _ => 8
  }
  let mut content_size = 0L
  for i in 0..<fcs_size {
    content_size = content_size | (data[at].to_int().to_int64() << (i * 8))
    at += 1
  }
  if fcs_size == 2 {
    content_size = content_size + 256L
  }
  if single_segment {
    window = content_size.to_int()
  }
  if window < 1024 {
    window = 1024
  }
  let frame = Frame::{
    out: [],
    window,
    repeats: [1, 4, 8],
    literals_tree: None,
    ll_table: None,
    of_table: None,
    ml_table: None,
  }
  let mut last = false
  while !last {
    if at + 3 > data.length() {
      raise @moonzip.Truncated(at~)
    }
    let header = data[at].to_int() |
      (data[at + 1].to_int() << 8) |
      (data[at + 2].to_int() << 16)
    at += 3
    last = (header & 1) != 0
    let kind = (header >> 1) & 3
    let size = header >> 3
    if kind == 0 {
      if at + size > data.length() {
        raise @moonzip.Truncated(at~)
      }
      for i in 0..<size {
        frame.out.push(data[at + i])
      }
      at += size
    } else if kind == 1 {
      if at >= data.length() {
        raise @moonzip.Truncated(at~)
      }
      let byte = data[at]
      at += 1
      for _ in 0..<size {
        frame.out.push(byte)
      }
    } else if kind == 2 {
      if at + size > data.length() {
        raise @moonzip.Truncated(at~)
      }
      decode_block(frame, data[at:at + size])
      at += size
    } else {
      raise @moonzip.Header(
        at=at - 3,
        what="a block type the format does not define",
      )
    }
    if limit >= 0 && frame.out.length() > limit {
      raise @moonzip.Exceeded(limit~)
    }
  }
  if content_size > 0L && frame.out.length().to_int64() != content_size {
    raise @moonzip.Length(
      want=content_size.to_int().reinterpret_as_uint(),
      got=frame.out.length(),
    )
  }
  if checksum {
    if at + 4 > data.length() {
      raise @moonzip.Truncated(at~)
    }
    let want = read32(data, at)
    at += 4
    let got = @moonzip.crc32(Bytes::from_array(frame.out)[:])
    if want != got {
      raise @moonzip.Checksum(want~, got~)
    }
  }
  (Bytes::from_array(frame.out), at)
}
