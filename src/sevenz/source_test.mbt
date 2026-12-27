// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "sevenz Archive::open over ByteSource" {
  let e1 = @sevenz.Entry::new("hello.txt", b"hello 7z bytesource")
  let e2 = @sevenz.Entry::new("dir/data.bin", b"0123456789abcdef")
  let archive = @sevenz.sevenz([e1, e2])
  let src = @slice.BytesSource::of(archive[:])
  let opened = @sevenz.Archive::open(src)
  assert_eq(opened.length(), 2)
  assert_eq(opened.names(), ["hello.txt", "dir/data.bin"])
  assert_eq(opened.entry("dir/data.bin"), Some(e2))
}
