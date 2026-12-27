///|
pub fn Reader::new(limit? : Int32) -> Reader {
  {
    held: [],
    limit: match limit {
      Some(n) => n
      None => -1
    },
    started: false,
    closed: false,
  }
}

///|
/// Feed a piece of the archive.
///
/// The signature and the version bytes are checked as soon as they are in, so a
/// file that is not a 7z archive is refused on its first six bytes rather than
/// after a gigabyte of them.
pub fn Reader::push(
  self : Reader,
  data : BytesView,
) -> Unit raise @moonzip.Refused {
  if self.closed {
    abort("7z: the reader is finished")
  }
  let at = self.held.length()
  self.held.resize(at + data.length(), b'\x00')
  for i in 0..<data.length() {
    self.held[at + i] = data[i]
  }
  if !self.started && self.held.length() >= 6 {
    for i in 0..<6 {
      if self.held[i].to_int() != magic[i] {
        raise @moonzip.Header(at=0, what="this is not a 7z archive")
      }
    }
    self.started = true
  }
}

///|
/// The directory has arrived: decode what it describes and hand back the members.
pub fn Reader::finish(self : Reader) -> Array[Entry] raise @moonzip.Refused {
  if self.closed {
    abort("7z: the reader is finished")
  }
  self.closed = true
  let archive = Bytes::from_array(self.held[:])
  self.held = []
  if !self.started && archive.length() >= 6 {
    for i in 0..<6 {
      if archive[i].to_int() != magic[i] {
        raise @moonzip.Header(at=0, what="this is not a 7z archive")
      }
    }
  }
  un7z(archive[:], limit=self.limit)
}
