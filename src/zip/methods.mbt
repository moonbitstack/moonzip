// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Built-in ZIP compression codecs for APPNOTE.TXT methods 12 (Bzip2),
/// 14 (LZMA), 93 (Zstd), and 95 (XZ).
priv struct Bzip2Zip {}

///|
impl Codec for Bzip2Zip with fn id(_self) {
  12
}

///|
impl Codec for Bzip2Zip with fn pack(_self, data) {
  @bzip2.bzip2(data)
}

///|
impl Codec for Bzip2Zip with fn unpack(_self, data, limit) {
  @bzip2.bunzip2(data, limit?)
}

///|
priv struct LzmaZip {}

///|
impl Codec for LzmaZip with fn id(_self) {
  14
}

///|
impl Codec for LzmaZip with fn pack(_self, data) {
  @lzma.lzma(data)
}

///|
impl Codec for LzmaZip with fn unpack(_self, data, limit) {
  if data.length() >= 9 {
    let props_len = data[2].to_int() | (data[3].to_int() << 8)
    if props_len == 5 &&
      (data[0] == 9 || data[0] == 19) &&
      data.length() >= 4 + props_len {
      let out : Array[Byte] = []
      for i in 0..<5 {
        out.push(data[4 + i])
      }
      // Unknown uncompressed size sentinel (-1 LE64) for standard ZIP LZMA streams.
      for _ in 0..<8 {
        out.push(0xFF)
      }
      for i in (4 + props_len)..<data.length() {
        out.push(data[i])
      }
      return @lzma.unlzma(Bytes::from_array(out)[:], limit?)
    }
  }
  @lzma.unlzma(data, limit?)
}

///|
priv struct ZstdZip {}

///|
impl Codec for ZstdZip with fn id(_self) {
  93
}

///|
impl Codec for ZstdZip with fn pack(_self, data) {
  @zstd.zstd(data)
}

///|
impl Codec for ZstdZip with fn unpack(_self, data, limit) {
  @zstd.unzstd(data, limit?)
}

///|
priv struct XzZip {}

///|
impl Codec for XzZip with fn id(_self) {
  95
}

///|
impl Codec for XzZip with fn pack(_self, data) {
  @xz.xz(data)
}

///|
impl Codec for XzZip with fn unpack(_self, data, limit) {
  @xz.unxz(data, limit?)
}

///|
/// Return the built-in `Codec` for APPNOTE method `id` (12, 14, 93, or 95).
pub fn default_codec(id : Int32) -> &Codec? {
  match id {
    12 => Some(Bzip2Zip::{ })
    14 => Some(LzmaZip::{ })
    93 => Some(ZstdZip::{ })
    95 => Some(XzZip::{ })
    _ => None
  }
}
