// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "zip built-in methods 12 (bzip2), 14 (lzma), 93 (zstd), 95 (xz)" {
  let body = b"repeating content for builtin zip compression methods! repeating content!"
  for id in [12, 14, 93, 95] {
    let entry = @zip.Entry::new("data.bin", body, kind=@zip.Kind::Other(id))
    let archive = @zip.zip([entry])
    let out = @zip.unzip(archive[:])
    assert_eq(out.length(), 1)
    assert_eq(out[0].data, body)
  }
}
