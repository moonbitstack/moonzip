// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "xxh32, xxh64, xxh3_64, xxh3_128 match streaming hashers" {
  let empty = b""
  assert_eq(@moonzip.xxh32(empty[:]), 0x02CC5D05U)
  assert_eq(@moonzip.xxh64(empty[:]), 0xEF46DB3751D8E999UL)

  let msg = b"The quick brown fox jumps over the lazy dog"
  let h32 = @moonzip.Xxh32::new(seed=42U)
  h32.push(msg[0:10])
  h32.push(msg[10:])
  assert_eq(h32.finish(), @moonzip.xxh32(msg[:], seed=42U))

  let h64 = @moonzip.Xxh64::new(seed=42UL)
  h64.push(msg[0:17])
  h64.push(msg[17:])
  assert_eq(h64.finish(), @moonzip.xxh64(msg[:], seed=42UL))

  // Test long input (> 240 bytes) for XXH3 streaming vs one-shot.
  let long = Bytes::makei(512, i => (i * 31 + 7).to_byte())
  let h3 = @moonzip.Xxh3::new(seed=99UL)
  h3.push(long[0:100])
  h3.push(long[100:333])
  h3.push(long[333:])
  assert_eq(h3.finish64(), @moonzip.xxh3_64(long[:], seed=99UL))
  assert_eq(h3.finish128(), @moonzip.xxh3_128(long[:], seed=99UL))
}
