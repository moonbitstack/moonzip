// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Constant-memory streaming tar `Reader`/`Writer` and random-access `TarIndex`
/// over `&@slice.ByteSource`.

///|
/// Metadata header yielded by `Reader` and stored in `TarIndex`.
#derive(Eq, Debug)
pub(all) struct Header {
  name : String
  size : Int64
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
/// Streaming tar writer emitting 512-byte-aligned records per entry.
pub struct Writer {
  mut finished : Bool
}

///|
/// Create a new streaming tar writer.
pub fn Writer::new() -> Writer {
  { finished: false, }
}

///|
/// Encode one entry (with optional PAX extended header) into stream bytes.
pub fn Writer::write_entry(self : Writer, entry : Entry) -> Bytes {
  let _ = self
  let out : Array[Byte] = []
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
  Bytes::from_array(out)
}

///|
/// Emit the two trailing zero blocks that terminate a tar stream.
pub fn Writer::finish(self : Writer) -> Bytes {
  if self.finished {
    return b""
  }
  self.finished = true
  Bytes::make(block * 2, b'\x00')
}

///|
/// Streaming incremental tar reader yielding entries as chunks arrive.
pub struct Reader {
  limits : @moonzip.Limits
  quota : @moonzip.Quota
  buf : Array[Byte]
  mut pos : Int32
  mut over_path : String?
  mut over_link : String?
  mut over_mtime : Int64?
  mut over_size : Int64?
  mut gnu_name : String?
  mut done : Bool
}

///|
/// Create a new streaming tar reader bounded by `limits`.
pub fn Reader::new(
  limits~ : @moonzip.Limits = @moonzip.Limits::default(),
) -> Reader {
  {
    limits,
    quota: @moonzip.Quota::new(limits~),
    buf: [],
    pos: 0,
    over_path: None,
    over_link: None,
    over_mtime: None,
    over_size: None,
    gnu_name: None,
    done: false,
  }
}

///|
/// Feed raw uncompressed tar bytes into the reader and drain every complete
/// entry currently buffered.
pub fn Reader::push(
  self : Reader,
  chunk : BytesView,
) -> Array[Entry] raise @moonzip.Refused {
  for b in chunk {
    self.buf.push(b)
  }
  let out : Array[Entry] = []
  while !self.done && self.buf.length() - self.pos >= block {
    let hdr_bytes = Bytes::from_array(self.buf[self.pos:self.pos + block])
    let hdr = hdr_bytes[:]
    if is_zero(hdr, 0) {
      self.done = true
      break
    }
    let size = match self.over_size {
      Some(s) => s
      None => read_octal(hdr, 124, 12)
    }
    if size < 0L || size > self.limits.max_bytes {
      let lim = if self.limits.max_bytes > 0x7FFFFFFFL {
        0x7FFFFFFF
      } else {
        self.limits.max_bytes.to_int()
      }
      raise @moonzip.Exceeded(limit=lim)
    }
    let body_len = size.to_int()
    let padded = (block - body_len % block) % block
    let need = block + body_len + padded
    if self.buf.length() - self.pos < need {
      break
    }
    let flag = hdr[156]
    let body = Bytes::from_array(
      self.buf[self.pos + block:self.pos + block + body_len],
    )
    self.pos += need
    match flag {
      b'x' => {
        for pair in pax_records_of(body[:]) {
          match pair.0 {
            "path" => self.over_path = Some(pair.1)
            "linkpath" => self.over_link = Some(pair.1)
            "mtime" => self.over_mtime = decimal(pair.1)
            "size" => self.over_size = decimal(pair.1)
            _ => ()
          }
        }
        continue
      }
      b'g' | b'K' => continue
      b'L' => {
        self.gnu_name = Some(text_of(body[:]))
        continue
      }
      _ => ()
    }
    self.quota.take_entry()
    self.quota.spend(size)
    let mut name = match self.gnu_name {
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
    match self.over_path {
      Some(wide) => name = wide
      None => ()
    }
    let link = match self.over_link {
      Some(wide) => wide
      None => text_of(hdr[157:157 + name_room])
    }
    let mtime = match self.over_mtime {
      Some(given) => given
      None => read_octal(hdr, 136, 12)
    }
    out.push({
      name,
      data: if flag == b'0' || flag == b'\x00' || flag == b'7' {
        body
      } else {
        b""
      },
      kind: kind_of(flag),
      mode: read_octal(hdr, 100, 8).to_int() & 0o7777,
      mtime,
      uid: read_octal(hdr, 108, 8).to_int(),
      gid: read_octal(hdr, 116, 8).to_int(),
      uname: text_of(hdr[265:265 + 32]),
      gname: text_of(hdr[297:297 + 32]),
      link,
    })
    self.over_path = None
    self.over_link = None
    self.over_mtime = None
    self.over_size = None
    self.gnu_name = None
  }
  // Compact consumed prefix to keep memory bounded.
  if self.pos > 0 {
    let rem = self.buf.length() - self.pos
    for i in 0..<rem {
      self.buf[i] = self.buf[self.pos + i]
    }
    let _ = self.buf.resize(rem, b'\x00')
    self.pos = 0
  }
  out
}

///|
/// Finish reading; raises `Refused::Truncated` if an entry payload is incomplete.
pub fn Reader::finish(self : Reader) -> Unit raise @moonzip.Refused {
  if !self.done && self.buf.length() > 0 {
    raise @moonzip.Truncated(at=self.buf.length())
  }
}
