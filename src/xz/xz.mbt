// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// The check an xz block carries: a checksum over the uncompressed data, after
/// the block's padding.
///
/// CRC-64 is xz's default; CRC-32 and none exist for streams that want them.
/// SHA-256 is in the format and is read here without being verified, because
/// verifying it would mean carrying a hash function this library does not have —
/// the stream still decodes, and the gap is stated rather than hidden.
#derive(Eq, Debug)
pub(all) enum Check {
  None
  Crc32
  Crc64
}

///|
pub extend Check with Eq::{equal, not_equal}

///|
pub extend Check with Debug::{to_repr}

///|
fn flag_of(check : Check) -> Int32 {
  match check {
    None => 0
    Crc32 => 1
    Crc64 => 4
  }
}

///|
fn size_of(check : Int32) -> Int32 {
  match check {
    0 => 0
    1..<=3 => 4
    4..<=6 => 8
    7..<=9 => 16
    10..<=12 => 32
    _ => 64
  }
}

///|
/// CRC-64 as xz uses it: the reflected ECMA-182 polynomial, starting and ending
/// complemented. Sixty-four bits because a block can be a gigabyte, and a
/// thirty-two-bit checksum over that much is a weaker claim than the format
/// wanted to make.
///
/// The struct is the same checksum kept as a state, which is what a block that is
/// still arriving needs: the check covers the bytes before they were compressed,
/// and a streaming writer never holds them all.
pub(all) struct Crc64 {
  mut sum : UInt64
}

///|
pub fn Crc64::new() -> Crc64 {
  { sum: 0xFFFFFFFFFFFFFFFFUL, }
}

///|
pub fn Crc64::push(self : Crc64, data : BytesView) -> Unit {
  let mut crc = self.sum
  for i in 0..<data.length() {
    crc = crc ^ data[i].to_uint().to_uint64()
    for _ in 0..<8 {
      crc = if (crc & 1UL) != 0UL {
        (crc >> 1) ^ 0xC96C5795D7870F42UL
      } else {
        crc >> 1
      }
    }
  }
  self.sum = crc
}

///|
pub fn Crc64::finish(self : Crc64) -> UInt64 {
  self.sum ^ 0xFFFFFFFFFFFFFFFFUL
}

///|
fn crc64(data : BytesView) -> UInt64 {
  let sum = Crc64::new()
  sum.push(data)
  sum.finish()
}

///|
fn check_of(data : BytesView, check : Check) -> Bytes {
  let out : Array[Byte] = []
  match check {
    None => ()
    Crc32 => {
      let sum = @moonzip.crc32(data)
      for i in 0..<4 {
        out.push(((sum >> (i * 8)) & 0xFFU).to_byte())
      }
    }
    Crc64 => {
      let mut left = crc64(data)
      for _ in 0..<8 {
        out.push((left & 0xFFUL).to_int().to_byte())
        left = left / 256UL
      }
    }
  }
  Bytes::from_array(out)
}

// ------------------------------------------------------------------- the varint

///|
/// xz's variable-length number: seven bits a byte, little-endian, high bit for
/// "another byte follows".
fn put_varint(out : Array[Byte], value : Int64) -> Unit {
  let mut left = value
  while left >= 0x80L {
    out.push(((left & 0x7FL) | 0x80L).to_int().to_byte())
    left = left / 128L
  }
  out.push(left.to_int().to_byte())
}

///|
fn get_varint(data : BytesView, at : Int32) -> (Int64, Int32)? {
  let mut value = 0L
  let mut scale = 1L
  let mut pos = at
  while pos < data.length() && scale <= 0x1000000000000000L {
    let byte = data[pos].to_int()
    pos += 1
    value = value + (byte & 0x7F).to_int64() * scale
    if (byte & 0x80) == 0 {
      return Some((value, pos))
    }
    scale = scale * 128L
  }
  None
}

// -------------------------------------------------------------------- the writer

///|
/// Compress into an xz stream.
///
/// One block holds everything; a stream of several blocks is what a parallel
/// compressor produces and a reader does not care either way. The block names
/// LZMA2 with a stated dictionary, the index follows it, and the footer closes
/// it — all three of which a reader checks before trusting a byte.
///
/// The block's data is padded to a four-byte boundary *before* its check, not
/// after: that is where the specification puts it, and a stream that pads
/// afterwards reads its own check three bytes early and is rejected by every
/// other implementation.
pub fn xz(
  data : BytesView,
  level~ : Int32 = 6,
  check~ : Check = Crc64,
) -> Bytes {
  guard level >= 0 && level <= 9 else {
    abort("xz: level \{level} is not between 0 and 9")
  }
  let out : Array[Byte] = []
  for b in [0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00] {
    out.push(b.to_byte())
  }
  let flags = Bytes::from_array([b'\x00', flag_of(check).to_byte()])
  for b in flags {
    out.push(b)
  }
  for b in check_of(flags[:], Crc32) {
    out.push(b)
  }
  let mut unpadded = 0
  if data.length() > 0 {
    let dictionary = @lzma.dictionary_for(level)
    let header : Array[Byte] = [0, 0]
    put_varint(header, 0x21L)
    put_varint(header, 1L)
    header.push(@lzma.dict_code(dictionary).to_byte())
    while (header.length() + 4) % 4 != 0 {
      header.push(0)
    }
    header[0] = (header.length() / 4).to_byte()
    let bytes = Bytes::from_array(header)
    let crc = @moonzip.crc32(bytes[:])
    for b in bytes {
      out.push(b)
    }
    for i in 0..<4 {
      out.push(((crc >> (i * 8)) & 0xFFU).to_byte())
    }
    let body = @lzma.lzma2(data, dictionary, level)
    for b in body {
      out.push(b)
    }
    // Padding belongs between the data and the check.
    while out.length() % 4 != 0 {
      out.push(0)
    }
    let stamp = check_of(data, check)
    for b in stamp {
      out.push(b)
    }
    unpadded = bytes.length() + 4 + body.length() + stamp.length()
  }
  let index : Array[Byte] = [0x00]
  put_varint(index, if data.length() > 0 { 1L } else { 0L })
  if data.length() > 0 {
    put_varint(index, unpadded.to_int64())
    put_varint(index, data.length().to_int64())
  }
  while (index.length() + 4) % 4 != 0 {
    index.push(0)
  }
  let index_crc = crc_of_array(index)
  for i in 0..<4 {
    index.push(((index_crc >> (i * 8)) & 0xFFU).to_byte())
  }
  let index_size = index.length()
  for b in index {
    out.push(b)
  }
  let tail : Array[Byte] = []
  let words = index_size / 4 - 1
  for i in 0..<4 {
    tail.push(((words >> (i * 8)) & 0xFF).to_byte())
  }
  for b in flags {
    tail.push(b)
  }
  let tail_crc = crc_of_array(tail)
  for i in 0..<4 {
    out.push(((tail_crc >> (i * 8)) & 0xFFU).to_byte())
  }
  for b in tail {
    out.push(b)
  }
  out.push(b'Y')
  out.push(b'Z')
  Bytes::from_array(out)
}
// -------------------------------------------------------------------- the reader
