// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub(all) struct Codec {}

///|
pub let codec : Codec = Codec::{ }

///|
pub impl @moonzip.Compressor for Codec with fn name(_self) {
  "bzip2"
}

///|
pub impl @moonzip.Compressor for Codec with fn compress(_self, input) {
  bzip2(input)
}

///|
pub impl @moonzip.Decompressor for Codec with fn name(_self) {
  "bzip2"
}

///|
pub impl @moonzip.Decompressor for Codec with fn decompress(
  _self,
  input,
  limit~,
) {
  bunzip2(input, limit~)
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn name(_self) {
  "bzip2"
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn push(self, input) {
  self.push(input)
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn flush(_self) {
  b""
}

///|
pub impl @moonzip.StreamCompressor for Writer with fn finish(self) {
  self.finish()
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn name(_self) {
  "bzip2"
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn push(self, input) {
  self.push(input)
}

///|
pub impl @moonzip.StreamDecompressor for Reader with fn finish(self) {
  self.finish()
}
