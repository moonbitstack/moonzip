///|
/// The file table: names, which of them have no data, times and attributes.
///
/// Each property is a block with its own length, which is what makes this
/// parseable by skipping: a property this package does not understand can be
/// stepped over rather than guessed at.
fn read_files(
  c : Cursor,
  streams : Streams,
) -> Array[FileRec] raise @moonzip.Refused {
  let count = c.uint64().to_int()
  if count < 0 || count > 1048576 {
    raise @moonzip.Header(
      at=c.at,
      what="an archive with an impossible file count",
    )
  }
  // Built one at a time, not with `Array::make`: a record with mutable fields is
  // boxed, and filling an array with one of them gives every slot the *same*
  // box. The symptom is an archive whose every entry is the last one written.
  let files : Array[FileRec] = []
  for _ in 0..<count {
    files.push(FileRec::{
      name: "",
      empty_stream: false,
      empty_file: false,
      anti: false,
      mtime: 0L,
      attributes: 0U,
    })
  }
  let _ = streams
  let mut empty_count = 0
  while true {
    let id = c.peek()
    if id == k_end {
      c.byte() |> ignore
      break
    }
    if id == k_dummy {
      c.byte() |> ignore
      let size = c.uint64().to_int()
      c.take(size) |> ignore
      continue
    }
    c.byte() |> ignore
    let size = c.uint64().to_int()
    if size < 0 || c.left() < size {
      raise @moonzip.Truncated(at=c.at)
    }
    let block = Cursor::new(c.take(size))
    // A `match` arm written as a bare name is a *binding*, not a comparison, so
    // these have to be ifs: `match id { k_empty_stream => ... }` compiles and
    // silently matches every id.
    if id == k_empty_stream {
      let flags = block.booleans(count, false)
      empty_count = 0
      for i in 0..<count {
        files[i].empty_stream = flags[i]
        if flags[i] {
          empty_count += 1
        }
      }
    } else if id == k_empty_file {
      let flags = block.booleans(empty_count, false)
      let mut k = 0
      for i in 0..<count {
        if files[i].empty_stream {
          files[i].empty_file = flags[k]
          k += 1
        }
      }
    } else if id == k_anti {
      let flags = block.booleans(empty_count, false)
      let mut k = 0
      for i in 0..<count {
        if files[i].empty_stream {
          files[i].anti = flags[k]
          k += 1
        }
      }
    } else if id == k_name {
      if block.byte() != 0 {
        raise @moonzip.Header(
          at=block.at,
          what="names kept in a separate stream, which is not implemented",
        )
      }
      for i in 0..<count {
        // 7-Zip writes backslashes, because it is a Windows format that outgrew
        // Windows; the rest of the world wants the other one.
        files[i].name = block.utf16().replace(old="\\", new="/")
      }
    } else if id == k_mtime {
      let flags = block.booleans(count, true)
      let _ = block.byte()
      for i in 0..<count {
        if flags[i] {
          // A Windows FILETIME: hundreds of nanoseconds since 1601. Unix seconds
          // is that minus the epoch difference, divided by ten million.
          let stamp = block.u64le()
          files[i].mtime = stamp / 10000000L - 11644473600L
        }
      }
    } else if id == k_attributes {
      let flags = block.booleans(count, true)
      let _ = block.byte()
      for i in 0..<count {
        if flags[i] {
          files[i].attributes = block.u32le()
        }
      }
    }
    // Every other property has already been stepped over by its length, which is
    // the point of a property that declares its own size.
  }
  files
}

// ------------------------------------------------------------------- the coders

///|
/// Apply one coder to a stream, producing exactly `want` bytes.
fn apply_coder(
  coder : Coder,
  data : BytesView,
  want : Int64,
  limit : Int32,
) -> Bytes raise @moonzip.Refused {
  let codec = coder.codec
  let bound = if want > 2147483647L { 2147483647 } else { want.to_int() }
  let effective = if limit >= 0 && bound > limit { limit } else { bound }
  if codec.length() == 1 && codec[0] == 0x00 {
    // Copy: the "compression" that only exists so a folder can be uniform.
    if data.length().to_int64() != want {
      raise @moonzip.Length(
        want=want.to_int().reinterpret_as_uint(),
        got=data.length(),
      )
    }
    return data.to_owned()
  }
  if codec.length() == 3 &&
    codec[0] == 0x03 &&
    codec[1] == 0x01 &&
    codec[2] == 0x01 {
    if coder.props.length() < 5 {
      raise @moonzip.Header(
        at=0,
        what="an LZMA coder without its five property bytes",
      )
    }
    let decoder = @lzma.Decoder::new(limit=effective)
    decoder.properties(coder.props[0].to_int())
    decoder.feed(data, bound) |> ignore
    let made = decoder.output()
    if made.length().to_int64() != want {
      raise @moonzip.Length(
        want=want.to_int().reinterpret_as_uint(),
        got=made.length(),
      )
    }
    return made
  }
  if codec.length() == 1 && codec[0] == 0x21 {
    let decoder = @lzma.Decoder::new(limit=effective)
    let made = @lzma.unlzma2(data, 0, decoder)
    if made.0.length().to_int64() != want {
      raise @moonzip.Length(
        want=want.to_int().reinterpret_as_uint(),
        got=made.0.length(),
      )
    }
    return made.0
  }
  if codec.length() == 3 &&
    codec[0] == 0x04 &&
    codec[1] == 0x02 &&
    codec[2] == 0x02 {
    let made = @bzip2.bunzip2(data, limit=effective)
    if made.length().to_int64() != want {
      raise @moonzip.Length(
        want=want.to_int().reinterpret_as_uint(),
        got=made.length(),
      )
    }
    return made
  }
  if codec.length() == 3 &&
    codec[0] == 0x04 &&
    codec[1] == 0x01 &&
    codec[2] == 0x08 {
    let made = @deflate.inflate(data, limit=effective)
    if made.length().to_int64() != want {
      raise @moonzip.Length(
        want=want.to_int().reinterpret_as_uint(),
        got=made.length(),
      )
    }
    return made
  }
  if codec.length() == 1 && codec[0] == 0x03 {
    // Delta: each byte is the difference from the one `distance` back. It is a
    // filter, not a compressor, and it exists because a delta of a table of
    // little-endian numbers is almost all zeros.
    let distance = if coder.props.length() > 0 {
      coder.props[0].to_int() + 1
    } else {
      1
    }
    let made : Array[Byte] = []
    for i in 0..<data.length() {
      let back = if i >= distance { made[i - distance].to_int() } else { 0 }
      made.push(((data[i].to_int() + back) & 0xFF).to_byte())
    }
    return Bytes::from_array(made)
  }
  raise @moonzip.Header(
    at=0,
    what="a compression method this package does not implement (\{method_label(codec)})",
  )
}

///|
/// A coder id as the specification writes it: the bytes in order, in hex.
fn method_label(codec : Array[Int32]) -> String {
  let out = StringBuilder()
  for i in 0..<codec.length() {
    if i > 0 {
      out.write_string(" ")
    }
    let byte = codec[i]
    let high = byte / 16
    let low = byte % 16
    out.write_char(hex_digit(high))
    out.write_char(hex_digit(low))
  }
  out.to_string()
}

///|
fn hex_digit(value : Int32) -> Char {
  if value < 10 {
    (48 + value).unsafe_to_char()
  } else {
    (87 + value).unsafe_to_char()
  }
}

///|
/// Run a folder's chain over its packed bytes.
fn decode_folder(
  folder : Folder,
  packed : BytesView,
  limit : Int32,
) -> Bytes raise @moonzip.Refused {
  let mut current = packed.to_owned()
  for i in 0..<folder.coders.length() {
    let want = if i < folder.unpack_sizes.length() {
      folder.unpack_sizes[i]
    } else {
      current.length().to_int64()
    }
    current = apply_coder(folder.coders[i], current[:], want, limit)
  }
  current
}
