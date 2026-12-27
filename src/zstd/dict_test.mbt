// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "zstd Dict encode, parse, and train_dict" {
  let s1 = b"{\"service\":\"moonzip\",\"status\":\"ok\",\"codec\":\"zstd\"}"
  let s2 = b"{\"service\":\"moonzip\",\"status\":\"err\",\"codec\":\"zstd\"}"
  let s3 = b"{\"service\":\"moonzip\",\"status\":\"ok\",\"codec\":\"lz4\"}"
  let dict = @zstd.train_dict([s1[:], s2[:], s3[:]], max_size=512)
  assert_true(dict.id() != 0U)
  assert_true(dict.content().length() > 0)
  let encoded = dict.encode()
  let parsed = @zstd.Dict::parse(encoded[:])
  assert_eq(parsed.id(), dict.id())
  assert_eq(parsed.content(), dict.content())
}
