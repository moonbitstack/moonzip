// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Random-access `.7z` archive reader backed by `&@slice.ByteSource`.
///
/// Allows callers to open large `.7z` containers over any paginated or virtual
/// byte source without forcing an entire file copy upfront.
pub struct Archive {
  source : &@slice.ByteSource
  entries : Array[Entry]
}

///|
/// Open a `.7z` archive over any `&@slice.ByteSource`.
pub fn Archive::open(
  source : &@slice.ByteSource,
  limit? : Int32,
) -> Archive raise @moonzip.Refused {
  let total = source.length()
  if total < 32L {
    raise @moonzip.Header(at=0, what="shorter than a 7z signature header")
  }
  let buf = @slice.read_bytes_at(source, 0L, total.to_int()) catch {
    _ => raise @moonzip.Truncated(at=0)
  }
  let entries = un7z(buf[:], limit?)
  { source, entries, }
}

///|
/// Number of entries in the opened `.7z` archive.
pub fn Archive::length(self : Archive) -> Int32 {
  self.entries.length()
}

///|
/// Every member's name inside the archive.
pub fn Archive::names(self : Archive) -> Array[String] {
  self.entries.map(e => e.name)
}

///|
/// Return the extracted entry matching `name`, if present.
pub fn Archive::entry(self : Archive, name : String) -> Entry? {
  for e in self.entries {
    if e.name == name {
      return Some(e)
    }
  }
  None
}

///|
/// Underlying byte source backing this archive.
pub fn Archive::source(self : Archive) -> &@slice.ByteSource {
  self.source
}
