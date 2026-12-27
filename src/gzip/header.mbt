///|
/// Where the body starts in a gathered header, or `None` while the header is
/// still short or its optional fields have not all arrived.
fn header_end(head : Array[Byte]) -> Int32? raise @moonzip.Refused {
  if head.length() < 10 {
    return None
  }
  if head[0] != b'\x1F' || head[1] != b'\x8B' {
    raise @moonzip.Header(at=0, what="not a gzip stream")
  }
  if head[2] != b'\x08' {
    raise @moonzip.Header(
      at=2,
      what="a compression method gzip does not define",
    )
  }
  let flags = head[3].to_int()
  if (flags & 0xE0) != 0 {
    raise @moonzip.Header(at=3, what="a reserved flag is set")
  }
  let mut at = 10
  if (flags & 0x04) != 0 {
    if head.length() < at + 2 {
      return None
    }
    let len = head[at].to_int() | (head[at + 1].to_int() << 8)
    at += 2 + len
    if head.length() < at {
      return None
    }
  }
  if (flags & 0x08) != 0 {
    match string_end(head, at) {
      None => return None
      Some(next) => at = next
    }
  }
  if (flags & 0x10) != 0 {
    match string_end(head, at) {
      None => return None
      Some(next) => at = next
    }
  }
  if (flags & 0x02) != 0 {
    if head.length() < at + 2 {
      return None
    }
    at += 2
  }
  Some(at)
}

///|
/// One past a NUL-terminated header string, or `None` while it is unfinished.
fn string_end(head : Array[Byte], from : Int32) -> Int32? {
  let mut at = from
  while at < head.length() && head[at] != b'\x00' {
    at += 1
  }
  if at >= head.length() {
    None
  } else {
    Some(at + 1)
  }
}

///|
/// A copy of `from` up to `to` as a byte string. A header is a dozen bytes, so
/// the copy is not worth avoiding.
fn bytes_from(a : Array[Byte], from : Int32, to : Int32) -> Bytes {
  let out : Array[Byte] = []
  for i in from..<to {
    out.push(a[i])
  }
  Bytes::from_array(out)
}
