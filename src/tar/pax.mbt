// Copyright 2026 Leo Cheng
// SPDX-License-Identifier: Apache-2.0

///|
/// Split a path into what fits the name field and what fits the prefix field, or
/// `None` when even that cannot hold it.
fn split_path(name : String) -> (String?, String) {
  if name.length() <= name_room {
    return (Some(name), "")
  }
  let mut at = name.length() - name_room
  while at < name.length() {
    if name.at(at) == '/' {
      let head = name[0:at].to_owned()
      let tail = name[at + 1:].to_owned()
      if head.length() <= 155 && tail.length() <= name_room {
        return (Some(tail), head)
      }
      return (None, "")
    }
    at += 1
  }
  (None, "")
}

///|
/// First `n` characters of `text` (used alongside a full PAX `path` record).
fn truncate(text : String, n : Int32) -> String {
  if text.length() <= n {
    text
  } else {
    text[0:n].to_owned()
  }
}

///|
/// Encode POSIX.1-2001 PAX extended header records: `LEN keyword=value\n`.
fn pax_records(pairs : Array[(String, String)]) -> Array[Byte] {
  let out : Array[Byte] = []
  for pair in pairs {
    let (key, value) = pair
    let rest = key.length() + value.length() + 3
    let mut total = rest
    while true {
      let digits = "\{total}".length()
      let next = digits + rest
      if next == total {
        break
      }
      total = next
    }
    for b in "\{total} \{key}=\{value}\n" {
      out.push((b.to_int() & 0xFF).to_byte())
    }
  }
  out
}

///|
/// Decode `LEN keyword=value\n` records from a PAX extended header body.
fn pax_records_of(body : BytesView) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let mut at = 0
  while at < body.length() {
    let mut digits = 0
    while at + digits < body.length() {
      let b = body[at + digits].to_int()
      if b < 48 || b > 57 {
        break
      }
      digits += 1
    }
    if digits == 0 {
      break
    }
    let total = match decimal(text_of(body[at:at + digits])) {
      Some(value) => value.to_int()
      None => break
    }
    if total <= 0 || at + total > body.length() {
      break
    }
    let record = body[at + digits + 1:at + total - 1]
    let mut split = 0
    while split < record.length() && record[split] != b'=' {
      split += 1
    }
    out.push((text_of(record[0:split]), text_of(record[split + 1:])))
    at += total
  }
  out
}

///|
/// Parse a signed decimal integer from a PAX record value.
fn decimal(text : String) -> Int64? {
  if text.length() == 0 {
    return None
  }
  let mut at = 0
  let mut negative = false
  if text.at(0) == '-' {
    negative = true
    at = 1
  }
  if at >= text.length() {
    return None
  }
  let mut value = 0L
  while at < text.length() {
    let c = text.at(at).to_int()
    if c < 48 || c > 57 {
      return None
    }
    value = value * 10L + (c - 48).to_int64()
    at += 1
  }
  Some(if negative { -value } else { value })
}

///|
/// Whether a 512-byte tar block is all zeroes (end-of-archive marker).
fn is_zero(archive : BytesView, at : Int32) -> Bool {
  let mut i = 0
  while i < block {
    if archive[at + i] != b'\x00' {
      return false
    }
    i += 1
  }
  true
}

///|
/// Decode an octal or GNU base-256 number from a fixed-width header field.
fn read_octal(header : BytesView, at : Int32, width : Int32) -> Int64 {
  if (header[at].to_int() & 0x80) != 0 {
    let mut value = (header[at].to_int() & 0x7F).to_int64()
    for i in 1..<width {
      value = (value << 8) | header[at + i].to_uint().to_int64()
    }
    return value
  }
  let mut value = 0L
  let mut i = 0
  while i < width {
    let b = header[at + i].to_int()
    if b == 0 || b == 32 {
      break
    }
    guard b >= 48 && b <= 55 else { break }
    value = value * 8L + (b - 48).to_int64()
    i += 1
  }
  value
}

///|
/// Decode a NUL-terminated ASCII/Latin-1 header field.
fn text_of(raw : BytesView) -> String {
  let mut stop = 0
  while stop < raw.length() && raw[stop] != b'\x00' {
    stop += 1
  }
  let out = StringBuilder()
  for i in 0..<stop {
    out.write_char(raw[i].to_int().unsafe_to_char())
  }
  out.to_string()
}

///|
/// Write a NUL-padded text field into a 512-byte tar header.
fn put_text(
  header : Array[Byte],
  at : Int32,
  width : Int32,
  text : String,
) -> Unit {
  let mut i = 0
  while i < width && i < text.length() {
    header[at + i] = (text.at(i).to_int() & 0xFF).to_byte()
    i += 1
  }
}

///|
/// Write an octal (or base-256 fallback) integer into a fixed-width header field.
fn put_octal(
  header : Array[Byte],
  at : Int32,
  width : Int32,
  value : Int64,
) -> Unit {
  let digits = width - 1
  let ceiling = 1L << (digits * 3)
  if value < 0L || value >= ceiling {
    let mut left = value
    for i in 0..<width {
      header[at + width - 1 - i] = (left & 0xFFL).to_int().to_byte()
      left = left / 256L
    }
    header[at] = (header[at].to_int() | 0x80).to_byte()
    return
  }
  let mut left = value
  for i in 0..<digits {
    let slot = at + digits - 1 - i
    header[slot] = ((left & 7L).to_int() + 48).to_byte()
    left = left >> 3
  }
  header[at + digits] = b'\x00'
}
