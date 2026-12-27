///|
/// A `.lzma` reader that is fed a piece at a time.
///
/// There are no blocks to wait for, so the reader stops wherever a token ends and
/// keeps the range coder's three registers — the range, the code and the read
/// position — to carry on from. What it will not do is stop in the middle of a
/// token: the probabilities have been updated by then, and a token cannot be
/// decoded twice. A token can consume at most a few hundred bytes, which is why
/// the reader waits until that much is in hand rather than trying and rewinding.
struct Reader {
  decoder : Decoder
  /// Bytes received and not yet decoded.
  mut pending : Array[Byte]
  /// The range coder's registers, and how far into `pending` it has read.
  mut at : Int32
  mut range : UInt32
  mut code : UInt32
  mut started : Bool
  /// The length the header promised, or -1 for "until the end marker".
  mut want : Int32
  /// The dictionary the header named, which bounds how much output is kept.
  mut dictionary : Int32
  mut done : Bool
  /// Zero at the header, one in the stream, two past the end marker.
  mut stage : Int32
}

///|
/// The most input one token can consume.
///
/// A bit renormalises at most six bytes — a probability never falls below
/// thirty-one of two thousand and forty-eight, so the range never needs more than
/// six shifts to come back — and a token is at most about fifty bits. Five
/// hundred and twelve bytes covers that with room to spare, and holding it back
/// costs a delay of that many bytes, not a copy.
let lookahead : Int32 = 512

///|
pub fn Reader::new(limit? : Int32) -> Reader {
  {
    decoder: Decoder::new(limit?),
    pending: [],
    at: 0,
    range: 0xFFFFFFFFU,
    code: 0U,
    started: false,
    want: -1,
    dictionary: 1 << 23,
    done: false,
    stage: 0,
  }
}

///|
fn Reader::drop(self : Reader, used : Int32) -> Unit {
  if used <= 0 {
    return
  }
  let rest : Array[Byte] = []
  for i in used..<self.pending.length() {
    rest.push(self.pending[i])
  }
  self.pending = rest
  self.at -= used
}

///|
/// Read the thirteen-byte header: the properties, the dictionary, and the length
/// or the all-ones that says there is none.
fn Reader::header(self : Reader) -> Bool raise @moonzip.Refused {
  if self.pending.length() < 13 {
    return false
  }
  let bytes = Bytes::from_array(self.pending)
  let view = bytes[:]
  self.decoder.properties(view[0].to_int())
  let mut dictionary = 0
  for i in 0..<4 {
    dictionary = dictionary | (view[1 + i].to_int() << (i * 8))
  }
  self.dictionary = if dictionary <= 0 { 1 << 16 } else { dictionary }
  let mut size = 0L
  for i in 0..<8 {
    size = size | (view[5 + i].to_uint().to_int64() << (i * 8))
  }
  self.want = if size < 0L || size > 0x7FFFFFFFL { -1 } else { size.to_int() }
  self.drop(13)
  self.stage = 1
  true
}

///|
/// Decode as many tokens as the bytes in hand allow, and hand back what they
/// produced.
fn Reader::decode(
  self : Reader,
  finished : Bool,
) -> Bytes raise @moonzip.Refused {
  let out : Array[Byte] = []
  if !self.started {
    if self.pending.length() < 5 {
      return Bytes::from_array(out)
    }
    if self.pending[0] != b'\x00' {
      raise @moonzip.Header(at=0, what="not a range-coded stream")
    }
    let bytes = Bytes::from_array(self.pending)
    let view = bytes[:]
    let mut code = 0U
    for i in 1..<5 {
      code = (code << 8) | view[i].to_uint()
    }
    self.code = code
    self.range = 0xFFFFFFFFU
    self.at = 5
    self.started = true
  }
  let mark = self.decoder.length()
  while !self.done {
    if self.want >= 0 && self.decoder.length() - self.want >= 0 {
      self.done = true
      break
    }
    let room = self.pending.length() - self.at
    // At the end of the stream there is nothing more coming, and the encoder's
    // five flushed zero bytes are exactly the padding a range decoder expects.
    if !finished && room < lookahead {
      break
    }
    let bytes = Bytes::from_array(self.pending)
    let rc = RangeDecoder::continuing(bytes[:], self.at, self.range, self.code)
    let ended = self.decoder.step(rc)
    self.at = rc.at
    self.range = rc.range
    self.code = rc.code
    if ended {
      self.done = true
    }
  }
  for b in self.decoder.since(mark) {
    out.push(b)
  }
  // Keep one dictionary: that is as far back as the next token can reach.
  self.decoder.trim(self.dictionary)
  self.drop(self.at)
  Bytes::from_array(out)
}

///|
pub fn Reader::push(
  self : Reader,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  for b in data {
    self.pending.push(b)
  }
  if self.stage == 0 && !self.header() {
    return b""
  }
  if self.stage == 2 {
    return b""
  }
  self.decode(false)
}

///|
pub fn Reader::finish(self : Reader) -> Bytes raise @moonzip.Refused {
  let tail = self.decode(true)
  if !self.done {
    raise @moonzip.Truncated(at=self.pending.length())
  }
  self.stage = 2
  tail
}
