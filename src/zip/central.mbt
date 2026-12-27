///|
/// Walk the central directory.
fn directory(archive : BytesView) -> Array[Listed] raise @moonzip.Refused {
  let end = end_record(archive)
  let out : Array[Listed] = []
  let mut at = end.start.to_int()
  for _ in 0..<end.count.to_int() {
    guard at + 46 <= archive.length() && read32(archive, at) == 0x02014B50U else {
      raise @moonzip.Header(
        at~,
        what="a central directory entry without its signature",
      )
    }
    let flags = read16(archive, at + 8)
    let name_len = read16(archive, at + 28)
    let extra_len = read16(archive, at + 30)
    let comment_len = read16(archive, at + 32)
    let head = at + 46
    guard head + name_len + extra_len + comment_len <= archive.length() else {
      raise @moonzip.Truncated(at~)
    }
    let extra = archive[head + name_len:head + name_len + extra_len]
    let mut packed = read32(archive, at + 20).to_int64()
    let mut unpacked = read32(archive, at + 24).to_int64()
    let mut offset = read32(archive, at + 42).to_int64()
    if packed == 0xFFFFFFFFL || unpacked == 0xFFFFFFFFL || offset == 0xFFFFFFFFL {
      // The field carries only the values whose four-byte home is a sentinel,
      // in the order the specification lists them.
      let wide = widen(
        extra,
        want_unpacked=unpacked == 0xFFFFFFFFL,
        want_packed=packed == 0xFFFFFFFFL,
        want_offset=offset == 0xFFFFFFFFL,
      )
      if unpacked == 0xFFFFFFFFL {
        match wide.unpacked {
          Some(v) => unpacked = v
          None =>
            raise @moonzip.Header(
              at=at + 24,
              what="a size that is in no field this reader can see",
            )
        }
      }
      if packed == 0xFFFFFFFFL {
        match wide.packed {
          Some(v) => packed = v
          None =>
            raise @moonzip.Header(
              at=at + 20,
              what="a size that is in no field this reader can see",
            )
        }
      }
      if offset == 0xFFFFFFFFL {
        match wide.offset {
          Some(v) => offset = v
          None =>
            raise @moonzip.Header(
              at=at + 42,
              what="an offset that is in no field this reader can see",
            )
        }
      }
    }
    // A method of 99 with the 0x9901 marker means the bytes are AES-encrypted;
    // that field names the method that was encrypted, the strength, and the AE
    // version. A bare 99 without the field is just a method a caller's codec
    // might own, which is why the marker and not the number alone decides.
    let method_field = read16(archive, at + 10)
    let (found, real_method, aes_strength, ae_version) = aes_info(extra)
    let (how, aes, ae) = if method_field == 99 && found {
      (real_method, aes_strength, ae_version)
    } else {
      (method_field, 0, 0)
    }
    out.push({
      name: text(archive[head:head + name_len]),
      how,
      sum: read32(archive, at + 16),
      packed,
      unpacked,
      mtime: unix_time(read16(archive, at + 12), read16(archive, at + 14)),
      comment: text(
        archive[head + name_len + extra_len:head +
        name_len +
        extra_len +
        comment_len],
      ),
      at: offset,
      flags,
      aes,
      ae,
    })
    at = head + name_len + extra_len + comment_len
  }
  out
}

///|
/// A name or a comment as text. A name that is not UTF-8 is read as Latin-1,
/// which is what the format said before the UTF-8 flag existed and what every
/// reader falls back to.
fn text(raw : BytesView) -> String {
  @utf8.decode(raw) catch {
    _ => {
      let out = StringBuilder()
      for b in raw {
        out.write_char(b.to_int().unsafe_to_char())
      }
      out.to_string()
    }
  }
}

///|
/// Expand one entry's payload, given how it is held and whether it is
/// encrypted.
fn unpack(
  payload : BytesView,
  how : Int32,
  at : Int32,
  limit : Int32?,
  password : String?,
  check : Byte,
  codecs : ArrayView[&Codec],
  aes~ : Int32 = 0,
) -> Bytes raise @moonzip.Refused {
  let plain = if aes > 0 {
    match password {
      Some(secret) => aes_decrypt(payload, secret, aes)
      None => raise @moonzip.Header(at~, what="an AES entry needs a password")
    }
  } else {
    match password {
      Some(secret) =>
        if payload.length() == 0 {
          raise @moonzip.Header(at~, what="an encrypted entry with no header")
        } else {
          zipcrypt_decrypt(payload, secret, check)
        }
      None => payload.to_owned()
    }
  }
  match how {
    0 => plain
    8 => @deflate.inflate(plain[:], limit?)
    other =>
      match pick(codecs, other) {
        Some(codec) => codec.unpack(plain[:], limit)
        None =>
          raise @moonzip.Header(
            at~,
            what="compression method \{other}, and no codec was supplied for it",
          )
      }
  }
}

///|
/// Whether a member's name is a directory's: the format's own convention, a
/// trailing slash, since there is no mode bit for it.
fn is_directory(name : String) -> Bool {
  name.has_suffix("/")
}

///|
/// The content one listed entry names.
fn content(
  archive : BytesView,
  listed : Listed,
  limit : Int32?,
  password : String?,
  codecs : ArrayView[&Codec],
) -> Bytes raise @moonzip.Refused {
  let at = listed.at.to_int()
  guard at >= 0 &&
    at + 30 <= archive.length() &&
    read32(archive, at) == 0x04034B50U else {
    raise @moonzip.Header(at~, what="an entry without a local header")
  }
  let name_len = read16(archive, at + 26)
  let extra_len = read16(archive, at + 28)
  let start = at + 30 + name_len + extra_len
  guard start.to_int64() + listed.packed <= archive.length().to_int64() else {
    raise @moonzip.Truncated(at=start)
  }
  let packed = archive[start:start + listed.packed.to_int()]
  // A directory carries no payload, so there is nothing to decrypt even when the
  // archive around it is encrypted: 7-Zip marks the directory's entry as a member
  // and leaves its flags at zero, and a reader that reached for a cipher there
  // would ask for twelve bytes that do not exist.
  if listed.packed == 0L && listed.unpacked == 0L && is_directory(listed.name) {
    return b""
  }
  // With a data descriptor the local header cannot carry the checksum, and the
  // byte that proves the password right came from the time instead.
  let check = if (listed.flags & 0x0008) != 0 {
    let (time, _) = dos_time(listed.mtime)
    ((time >> 8) & 0xFF).to_byte()
  } else {
    ((listed.sum >> 24) & 0xFFU).to_byte()
  }
  let data = unpack(
    packed,
    listed.how,
    at + 8,
    limit,
    password,
    check,
    codecs,
    aes=aes_bits(listed.aes),
  )
  if data.length().to_int64() != listed.unpacked {
    raise @moonzip.Length(
      want=listed.unpacked.to_int().reinterpret_as_uint(),
      got=data.length(),
    )
  }
  // AE-2 zeroes the CRC — the authentication tag already proved integrity — so
  // there is nothing to check there. AE-1 keeps it, and an entry that is not
  // AES at all carries the ordinary CRC.
  if listed.ae != 2 {
    let got = @moonzip.crc32(data[:])
    guard got == listed.sum else {
      raise @moonzip.Checksum(want=listed.sum, got~)
    }
  }
  data
}

///|
/// Every entry's name, without decompressing anything.
///
/// The central directory is a table at the end of the archive that names every
/// member; reading it costs nothing next to expanding them. This is what a
/// caller listing an archive wants, and what `zipfile.namelist()` is.
pub fn names(archive : BytesView) -> Array[String] raise @moonzip.Refused {
  directory(archive).map(listed => listed.name)
}

///|
/// One entry by name, expanding only that one.
///
/// `None` for a name the archive does not hold — asking whether something is in
/// an archive is a question, not a failure. A name that is there but whose
/// content is damaged still raises: that is a broken archive, not an absent
/// member.
pub fn entry(
  archive : BytesView,
  name : String,
  limit? : Int32,
  codecs~ : ArrayView[&Codec] = [],
  password? : String,
) -> Entry? raise @moonzip.Refused {
  for listed in directory(archive) {
    if listed.name == name {
      return Some({
        name: listed.name,
        data: content(archive, listed, limit, password, codecs),
        kind: kind_of(listed.how),
        mtime: listed.mtime,
        comment: listed.comment,
      })
    }
  }
  None
}

///|
/// Every entry, expanded.
///
/// `limit` bounds what one entry may expand to. An archive is worth bounding
/// even more than a single stream is: a few kilobytes of archive can declare a
/// hundred members that each claim to be a gigabyte.
pub fn unzip(
  archive : BytesView,
  limit? : Int32,
  codecs~ : ArrayView[&Codec] = [],
  password? : String,
) -> Array[Entry] raise @moonzip.Refused {
  let out : Array[Entry] = []
  for listed in directory(archive) {
    out.push({
      name: listed.name,
      data: content(archive, listed, limit, password, codecs),
      kind: kind_of(listed.how),
      mtime: listed.mtime,
      comment: listed.comment,
    })
  }
  out
}
