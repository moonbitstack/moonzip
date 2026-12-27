///|
/// Every folder decoded and cut into its substreams, in archive order.
fn decode_streams(
  source : &RandomAccess,
  streams : Streams,
  limit : Int32,
) -> Array[Bytes] raise @moonzip.Refused {
  let out : Array[Bytes] = []
  let pack = match streams.pack {
    Some(p) => p
    None => return out
  }
  if pack.sizes.length() != streams.folders.length() {
    raise @moonzip.Header(
      at=0,
      what="a pack table whose stream count does not match its folder count",
    )
  }
  // Where the packed bytes begin: the format counts from the byte after the
  // signature header, so an archive can be moved without rewriting its offsets.
  let mut at = 32L + pack.pos
  let whole = source.size()
  for f in 0..<streams.folders.length() {
    let size = pack.sizes[f]
    if size < 0L || at + size > whole {
      raise @moonzip.Truncated(at=whole.to_int())
    }
    // One folder, read where it lies and released when the next one starts.
    let packed = source.read(at, size.to_int())
    at = at + size
    if pack.defined[f] {
      let got = @moonzip.crc32(packed)
      if got != pack.crcs[f] {
        raise @moonzip.Checksum(want=pack.crcs[f], got~)
      }
    }
    let body = decode_folder(streams.folders[f], packed, limit)

    let folder = streams.folders[f]
    let counts = match streams.subs {
      Some(sub) => sub.counts[f]
      None => 1
    }
    // A folder's own checksum covers all of its output, which is the whole folder
    // only when it holds one file. With more, the checksums are in the substream
    // table below instead.
    if folder.crc_defined && counts == 1 {
      let got = @moonzip.crc32(body[:])
      if got != folder.crc {
        raise @moonzip.Checksum(want=folder.crc, got~)
      }
    }
    let mut cursor = 0
    let index = substream_base(streams, f)
    for k in 0..<counts {
      let size = match streams.subs {
        Some(sub) => sub.sizes[index + k]
        None => folder_size(folder)
      }
      if size < 0L || cursor.to_int64() + size > body.length().to_int64() {
        raise @moonzip.Header(
          at=0,
          what="a substream that runs past its folder",
        )
      }
      let piece = body[cursor:cursor + size.to_int()].to_owned()
      cursor += size.to_int()
      match streams.subs {
        Some(sub) =>
          if sub.defined[index + k] {
            let got = @moonzip.crc32(piece)
            if got != sub.crcs[index + k] {
              raise @moonzip.Checksum(want=sub.crcs[index + k], got~)
            }
          }
        None => ()
      }
      out.push(piece)
    }
    if limit >= 0 {
      let mut total = 0
      for piece in out {
        total += piece.length()
      }
      if total > limit {
        raise @moonzip.Exceeded(limit~)
      }
    }
  }
  out
}

///|
/// Where the substreams of folder `f` begin in the flat size table.
fn substream_base(streams : Streams, f : Int32) -> Int32 {
  match streams.subs {
    None => 0
    Some(sub) => {
      let mut base = 0
      for i in 0..<f {
        base += sub.counts[i]
      }
      base
    }
  }
}

///|
/// The names in an archive, without decompressing anything.
///
/// Reading a directory should not cost the directory's contents, which for a
/// solid archive would be the whole thing.
pub fn names(archive : BytesView) -> Array[String] raise @moonzip.Refused {
  names_from(Memory::new(archive))
}

///|
/// The names in an archive a source is reading, without decompressing anything.
pub fn names_from(
  source : &RandomAccess,
) -> Array[String] raise @moonzip.Refused {
  // The header only, which for an archive whose directory is itself compressed
  // means decompressing the directory and nothing else.
  open_archive(source).files.map(file => file.name)
}
