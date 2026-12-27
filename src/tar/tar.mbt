// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// What a member of an archive is.
#derive(Eq, Debug)
pub(all) enum Tarball {
  File
  Directory
  Symlink
  Hardlink
  Other(Byte)
}

///|
pub extend Tarball with Eq::{equal, not_equal}

///|
pub extend Tarball with Debug::{to_repr}

///|
/// One member of an archive.
#derive(Eq, Debug)
pub(all) struct Entry {
  name : String
  data : Bytes
  kind : Tarball
  mode : Int32
  mtime : Int64
  uid : Int32
  gid : Int32
  uname : String
  gname : String
  link : String
}

///|
pub extend Entry with Eq::{equal, not_equal}

///|
pub extend Entry with Debug::{to_repr}

///|
/// A file with only a name and its content.
pub fn Entry::new(
  name : String,
  data : Bytes,
  kind~ : Tarball = File,
  mode~ : Int32 = 0o644,
  mtime~ : Int64 = 0L,
) -> Entry {
  {
    name,
    data,
    kind,
    mode: if kind is Directory {
      0o755
    } else {
      mode
    },
    mtime,
    uid: 0,
    gid: 0,
    uname: "",
    gname: "",
    link: "",
  }
}

///|
/// A directory entry.
pub fn Entry::directory(name : String, mode~ : Int32 = 0o755) -> Entry {
  {
    name: if name.has_suffix("/") {
      name
    } else {
      name + "/"
    },
    data: b"",
    kind: Directory,
    mode,
    mtime: 0L,
    uid: 0,
    gid: 0,
    uname: "",
    gname: "",
    link: "",
  }
}

///|
/// A symbolic link.
pub fn Entry::symlink(name : String, target : String) -> Entry {
  {
    name,
    data: b"",
    kind: Symlink,
    mode: 0o777,
    mtime: 0L,
    uid: 0,
    gid: 0,
    uname: "",
    gname: "",
    link: target,
  }
}

///|
let block : Int32 = 512

///|
let name_room : Int32 = 100

///|
fn flag_of(kind : Tarball) -> Byte {
  match kind {
    File => b'0'
    Directory => b'5'
    Symlink => b'2'
    Hardlink => b'1'
    Other(byte) => byte
  }
}

///|
fn kind_of(byte : Byte) -> Tarball {
  match byte {
    b'0' | b'\x00' => File
    b'5' => Directory
    b'2' => Symlink
    b'1' => Hardlink
    other => Other(other)
  }
}
