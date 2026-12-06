// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
pub(all) struct Codec {}

///|
pub let codec : Codec = Codec::{ }

///|
pub impl @moonzip.Compressor for Codec with fn name(_self) {
  "snappy"
}

///|
pub impl @moonzip.Compressor for Codec with fn compress(_self, input) {
  snappy(input)
}

///|
pub impl @moonzip.Decompressor for Codec with fn name(_self) {
  "snappy"
}

///|
pub impl @moonzip.Decompressor for Codec with fn decompress(
  _self,
  input,
  limit~,
) {
  unsnappy(input, limit~)
}
