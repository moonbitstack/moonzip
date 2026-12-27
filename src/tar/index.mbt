// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
priv struct IndexedEntry {
  header : Header
  data_offset : Int64
}

///|
/// Random-access tar index built over any `&@slice.ByteSource` by scanning only
/// 512-byte headers and skipping member payloads.
struct TarIndex {
  source : &@slice.ByteSource
  entries : Array[IndexedEntry]
}

///|
fn read_src(
  src : &@slice.ByteSource,
  off : Int64,
  len : Int32,
) -> Bytes raise @moonzip.Refused {
  @slice.read_bytes_at(src, off, len) catch {
    _ => raise @moonzip.Truncated(at=off.to_int())
  }
}

///|
/// Index a tar archive over `&@slice.ByteSource` without loading file bodies.
pub fn TarIndex::open(
  source : &@slice.ByteSource,
  limits~ : @moonzip.Limits = @moonzip.Limits::default(),
) -> TarIndex raise @moonzip.Refused {
  let total = source.length()
  let quota = @moonzip.Quota::new(limits~)
  let entries : Array[IndexedEntry] = []
  let mut at = 0L
  let mut over_path : String? = None
  let mut over_link : String? = None
  let mut over_mtime : Int64? = None
  let mut over_size : Int64? = None
  let mut gnu_name : String? = None
  while at + block.to_int64() <= total {
    let hdr_bytes = read_src(source, at, block)
    let hdr = hdr_bytes[:]
    if is_zero(hdr, 0) {
      break
    }
    let size = match over_size {
      Some(s) => s
      None => read_octal(hdr, 124, 12)
    }
    let flag = hdr[156]
    let body_at = at + block.to_int64()
    let pad = (block.to_int64() - size % block.to_int64()) % block.to_int64()
    if body_at + size > total {
      raise @moonzip.Truncated(at=body_at.to_int())
    }
    match flag {
      b'x' => {
        let body = read_src(source, body_at, size.to_int())
        for pair in pax_records_of(body[:]) {
          match pair.0 {
            "path" => over_path = Some(pair.1)
            "linkpath" => over_link = Some(pair.1)
            "mtime" => over_mtime = decimal(pair.1)
            "size" => over_size = decimal(pair.1)
            _ => ()
          }
        }
        at = body_at + size + pad
        continue
      }
      b'g' | b'K' => {
        at = body_at + size + pad
        continue
      }
      b'L' => {
        let body = read_src(source, body_at, size.to_int())
        gnu_name = Some(text_of(body[:]))
        at = body_at + size + pad
        continue
      }
      _ => ()
    }
    quota.take_entry()
    let mut name = match gnu_name {
      Some(wide) => wide
      None => {
        let short = text_of(hdr[0:name_room])
        let prefix = text_of(hdr[345:345 + 155])
        if prefix.length() > 0 {
          prefix + "/" + short
        } else {
          short
        }
      }
    }
    match over_path {
      Some(wide) => name = wide
      None => ()
    }
    let link = match over_link {
      Some(wide) => wide
      None => text_of(hdr[157:157 + name_room])
    }
    let mtime = match over_mtime {
      Some(given) => given
      None => read_octal(hdr, 136, 12)
    }
    entries.push({
      header: {
        name,
        size,
        kind: kind_of(flag),
        mode: read_octal(hdr, 100, 8).to_int() & 0o7777,
        mtime,
        uid: read_octal(hdr, 108, 8).to_int(),
        gid: read_octal(hdr, 116, 8).to_int(),
        uname: text_of(hdr[265:265 + 32]),
        gname: text_of(hdr[297:297 + 32]),
        link,
      },
      data_offset: body_at,
    })
    over_path = None
    over_link = None
    over_mtime = None
    over_size = None
    gnu_name = None
    at = body_at + size + pad
  }
  { source, entries, }
}

///|
/// List all indexed member names.
pub fn TarIndex::names(self : TarIndex) -> Array[String] {
  self.entries.map(e => e.header.name)
}

///|
/// Fetch a single member by name from the underlying `&@slice.ByteSource`.
pub fn TarIndex::entry(
  self : TarIndex,
  name : String,
  limit? : Int32,
) -> Entry? raise @moonzip.Refused {
  for item in self.entries {
    if item.header.name == name {
      match limit {
        Some(lim) =>
          if item.header.size > lim.to_int64() {
            raise @moonzip.Exceeded(limit=lim)
          }
        None => ()
      }
      let data = if item.header.kind is File && item.header.size > 0L {
        read_src(self.source, item.data_offset, item.header.size.to_int())
      } else {
        b""
      }
      return Some({
        name: item.header.name,
        data,
        kind: item.header.kind,
        mode: item.header.mode,
        mtime: item.header.mtime,
        uid: item.header.uid,
        gid: item.header.gid,
        uname: item.header.uname,
        gname: item.header.gname,
        link: item.header.link,
      })
    }
  }
  None
}
