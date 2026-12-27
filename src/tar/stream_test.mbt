// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
test "tar streaming, TarIndex, and tarzst/tarbz2/tarxz roundtrip" {
  let entries : Array[@tar.Entry] = [
    @tar.Entry::new("a.txt", b"hello tar stream"),
    @tar.Entry::new("sub/b.txt", b"second entry payload"),
  ]
  assert_eq(@tar.untarzst(@tar.tarzst(entries[:])[:]), entries)
  assert_eq(@tar.untarbz2(@tar.tarbz2(entries[:])[:]), entries)
  assert_eq(@tar.untarxz(@tar.tarxz(entries[:])[:]), entries)

  let w = @tar.Writer::new()
  let mut stream = b""
  for e in entries {
    stream = stream + w.write_entry(e)
  }
  stream = stream + w.finish()

  let r = @tar.Reader::new()
  let got : Array[@tar.Entry] = []
  let mut at = 0
  while at < stream.length() {
    let stop = if stream.length() - at < 128 {
      stream.length()
    } else {
      at + 128
    }
    for e in r.push(stream[at:stop]) {
      got.push(e)
    }
    at = stop
  }
  r.finish()
  assert_eq(got, entries)

  let src = @slice.BytesSource::of(stream[:])
  let idx = @tar.TarIndex::open(src)
  assert_eq(idx.names(), ["a.txt", "sub/b.txt"])
  assert_eq(idx.entry("sub/b.txt"), Some(entries[1]))
}
