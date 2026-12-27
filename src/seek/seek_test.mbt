// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "SeekableZstd and BGZF random read_at across frame boundaries" {
  let raw = Bytes::makei(5000, i => (i * 17 + 3).to_byte())
  let zpacked = @seek.encode_zstd(raw[:], frame_size=1024)
  let zsrc = @slice.BytesSource::of(zpacked[:])
  let zr = @seek.SeekReader::open(zsrc)
  assert_eq(zr.kind(), @seek.Kind::SeekableZstd)
  assert_eq(zr.length(), 5000L)
  assert_eq(zr.frame_count(), 5)
  let dst = @slice.MutByteSlice::alloc(1500)
  let n = zr.read_at(900L, dst)
  assert_eq(n, 1500)
  assert_eq(dst.to_bytes(), raw[900:2400].to_owned())

  let bpacked = @seek.encode_bgzf(raw[:], frame_size=1024)
  let bsrc = @slice.BytesSource::of(bpacked[:])
  let br = @seek.SeekReader::open(bsrc)
  assert_eq(br.kind(), @seek.Kind::Bgzf)
  assert_eq(br.length(), 5000L)
  let dst2 = @slice.MutByteSlice::alloc(1200)
  let n2 = br.read_at(1500L, dst2)
  assert_eq(n2, 1200)
  assert_eq(dst2.to_bytes(), raw[1500:2700].to_owned())
}
