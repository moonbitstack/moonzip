// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub(all) struct Codec {}

///|
pub let codec : Codec = Codec::{ }

///|
pub impl @moonzip.Compressor for Codec with fn name(_self) {
  "zlib"
}

///|
pub impl @moonzip.Compressor for Codec with fn compress(_self, input) {
  zlib(input)
}

///|
pub impl @moonzip.Decompressor for Codec with fn name(_self) {
  "zlib"
}

///|
pub impl @moonzip.Decompressor for Codec with fn decompress(
  _self,
  input,
  limit~,
) {
  unzlib(input, limit~)
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn name(_self) {
  "zlib"
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn push(self, input) {
  self.push(input)
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn flush(self) {
  self.emit(self.inner.flush())
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn finish(self) {
  self.finish()
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn name(_self) {
  "zlib"
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn push(self, input) {
  self.push(input)
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn finish(self) {
  self.finish()
}
