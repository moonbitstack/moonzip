// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "lz4_hc and frame_hc roundtrip" {
  let buf : Array[Byte] = []
  for _ in 0..<40 {
    for b in b"moonzip lz4 hc repeating payload! " {
      buf.push(b)
    }
  }
  let raw = Bytes::from_array(buf)
  let packed = @lz4.lz4_hc(raw[:], level=9)
  assert_true(packed.length() < raw.length())
  assert_eq(@lz4.unlz4(packed[:]), raw)

  let framed = @lz4.frame_hc(raw[:], level=9)
  assert_eq(@lz4.unframe(framed[:]), raw)
}
