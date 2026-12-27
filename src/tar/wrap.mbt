// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Write a POSIX USTAR/PAX tar archive.
pub fn tar(entries : ArrayView[Entry]) -> Bytes {
  let out : Array[Byte] = []
  for entry in entries {
    let mut name = entry.name
    if entry.kind is Directory && !name.has_suffix("/") {
      name = name + "/"
    }
    let (short, prefix) = split_path(name)
    let mut pax : Array[Byte] = []
    if short is None {
      pax = pax_records([("path", name)])
    }
    if entry.link.length() > name_room {
      pax = pax + pax_records([("linkpath", entry.link)])
    }
    if pax.length() > 0 {
      write_member(
        out,
        {
          name: "PaxHeaders/moonzip",
          data: Bytes::from_array(pax),
          kind: Other(b'x'),
          mode: 0o644,
          mtime: entry.mtime,
          uid: 0,
          gid: 0,
          uname: "",
          gname: "",
          link: "",
        },
        "PaxHeaders/moonzip",
        "",
      )
    }
    let shown = match short {
      Some(text) => text
      None => truncate(name, name_room)
    }
    write_member(out, entry, shown, prefix)
  }
  for _ in 0..<2 {
    for _ in 0..<block {
      out.push(0)
    }
  }
  Bytes::from_array(out)
}

///|
/// Write one tar header, its payload, and trailing block padding.
fn write_member(
  out : Array[Byte],
  entry : Entry,
  name : String,
  prefix : String,
) -> Unit {
  let header : Array[Byte] = Array::make(block, b'\x00')
  put_text(header, 0, name_room, name)
  put_octal(header, 100, 8, entry.mode.to_int64() & 0o7777L)
  put_octal(header, 108, 8, entry.uid.to_int64())
  put_octal(header, 116, 8, entry.gid.to_int64())
  let size = match entry.kind {
    File | Other(b'x') | Other(b'g') => entry.data.length().to_int64()
    _ => 0L
  }
  put_octal(header, 124, 12, size)
  put_octal(header, 136, 12, entry.mtime)
  for i in 148..<156 {
    header[i] = b' '
  }
  header[156] = flag_of(entry.kind)
  put_text(header, 157, name_room, entry.link)
  put_text(header, 257, 6, "ustar")
  put_text(header, 263, 2, "00")
  put_text(header, 265, 32, entry.uname)
  put_text(header, 297, 32, entry.gname)
  put_octal(header, 329, 8, 0L)
  put_octal(header, 337, 8, 0L)
  put_text(header, 345, 155, prefix)
  let mut sum = 0L
  for b in header {
    sum += b.to_int().to_int64()
  }
  put_octal(header, 148, 7, sum)
  header[155] = b' '
  for b in header {
    out.push(b)
  }
  if size > 0L {
    for b in entry.data {
      out.push(b)
    }
  }
  let used = (size % block.to_int64()).to_int()
  let mut pad = if used == 0 { 0 } else { block - used }
  while pad > 0 {
    out.push(0)
    pad -= 1
  }
}

///|
/// Read a POSIX USTAR/PAX (and GNU long-name) tar archive.
pub fn untar(
  archive : BytesView,
  limit? : Int32,
) -> Array[Entry] raise @moonzip.Refused {
  scan(
    archive,
    match limit {
      Some(n) => n
      None => -1
    },
    true,
  )
}

///|
fn scan(
  archive : BytesView,
  bound : Int32,
  bodies : Bool,
) -> Array[Entry] raise @moonzip.Refused {
  let out : Array[Entry] = []
  let mut at = 0
  let mut over_path : String? = None
  let mut over_link : String? = None
  let mut over_mtime : Int64? = None
  let mut over_size : Int64? = None
  let mut gnu_name : String? = None
  while at + block <= archive.length() {
    if is_zero(archive, at) {
      break
    }
    let header = archive[at:at + block]
    let size = read_octal(header, 124, 12)
    let flag = header[156]
    let body_at = at + block
    let body_len = if size > 0L { size.to_int() } else { 0 }
    guard body_at + body_len <= archive.length() else {
      raise @moonzip.Truncated(at=body_at)
    }
    if bound >= 0 && body_len > bound {
      raise @moonzip.Exceeded(limit=bound)
    }
    let body = archive[body_at:body_at + body_len]
    let padded = (block - body_len % block) % block
    at = body_at + body_len + padded
    match flag {
      b'x' => {
        for pair in pax_records_of(body) {
          let (key, value) = pair
          match key {
            "path" => over_path = Some(value)
            "linkpath" => over_link = Some(value)
            "mtime" => over_mtime = decimal(value)
            "size" => over_size = decimal(value)
            _ => ()
          }
        }
        continue
      }
      b'g' => continue
      b'L' => {
        gnu_name = Some(text_of(body))
        continue
      }
      b'K' => continue
      _ => ()
    }
    let mut name = match gnu_name {
      Some(wide) => wide
      None => {
        let short = text_of(header[0:name_room])
        let prefix = text_of(header[345:345 + 155])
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
      None => text_of(header[157:157 + name_room])
    }
    let mtime = match over_mtime {
      Some(given) => given
      None => read_octal(header, 136, 12)
    }
    let _ = over_size
    out.push({
      name,
      data: if bodies && (flag == b'0' || flag == b'\x00' || flag == b'7') {
        body.to_owned()
      } else {
        b""
      },
      kind: kind_of(flag),
      mode: read_octal(header, 100, 8).to_int() & 0o7777,
      mtime,
      uid: read_octal(header, 108, 8).to_int(),
      gid: read_octal(header, 116, 8).to_int(),
      uname: text_of(header[265:265 + 32]),
      gname: text_of(header[297:297 + 32]),
      link,
    })
    over_path = None
    over_link = None
    over_mtime = None
    over_size = None
    gnu_name = None
  }
  out
}

///|
/// List every entry name without allocating member bodies.
pub fn names(archive : BytesView) -> Array[String] raise @moonzip.Refused {
  scan(archive, -1, false).map(entry => entry.name)
}

///|
/// Write a `.tar.gz` archive.
pub fn targz(entries : ArrayView[Entry], level~ : Int32 = 6) -> Bytes {
  @gzip.gzip(tar(entries)[:], level~)
}

///|
/// Read a `.tar.gz` archive.
pub fn untargz(
  archive : BytesView,
  limit? : Int32,
) -> Array[Entry] raise @moonzip.Refused {
  untar(@gzip.gunzip(archive, limit?)[:], limit?)
}

///|
/// Write a `.tar.zst` archive.
pub fn tarzst(entries : ArrayView[Entry], level~ : Int32 = 3) -> Bytes {
  @zstd.zstd(tar(entries)[:], level~)
}

///|
/// Read a `.tar.zst` archive.
pub fn untarzst(
  archive : BytesView,
  limit? : Int32,
) -> Array[Entry] raise @moonzip.Refused {
  untar(@zstd.unzstd(archive, limit?)[:], limit?)
}

///|
/// Write a `.tar.bz2` archive.
pub fn tarbz2(entries : ArrayView[Entry], level~ : Int32 = 6) -> Bytes {
  @bzip2.bzip2(tar(entries)[:], level~)
}

///|
/// Read a `.tar.bz2` archive.
pub fn untarbz2(
  archive : BytesView,
  limit? : Int32,
) -> Array[Entry] raise @moonzip.Refused {
  untar(@bzip2.bunzip2(archive, limit?)[:], limit?)
}

///|
/// Write a `.tar.xz` archive.
pub fn tarxz(entries : ArrayView[Entry], level~ : Int32 = 6) -> Bytes {
  @xz.xz(tar(entries)[:], level~)
}

///|
/// Read a `.tar.xz` archive.
pub fn untarxz(
  archive : BytesView,
  limit? : Int32,
) -> Array[Entry] raise @moonzip.Refused {
  untar(@xz.unxz(archive, limit?)[:], limit?)
}
