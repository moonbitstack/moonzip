///|
/// The five-bit distance codes of a fixed block, reversed the same way.
let fixed_distance : FixedArray[Int32] = {
  let out = FixedArray::make(32, 0)
  for sym in 0..<32 {
    let mut flipped = 0
    for i in 0..<5 {
      flipped = (flipped << 1) | ((sym >> i) & 1)
    }
    out[sym] = flipped
  }
  out
}

///|
/// A table of codes reversed for the stream's bit order, each packed with its
/// width as `reversed << 5 | width`, so that writing one symbol is two shifts and
/// no second lookup.
fn pack_codes(
  codes : FixedArray[Int32],
  widths : FixedArray[Int32],
  n : Int32,
) -> FixedArray[Int32] {
  let out = FixedArray::make(n, 0)
  for sym in 0..<n {
    let width = widths[sym]
    let mut flipped = 0
    for i in 0..<width {
      flipped = (flipped << 1) | ((codes[sym] >> i) & 1)
    }
    out[sym] = (flipped << 5) | width
  }
  out
}

///|
fn emit(bw : BitWriter, sym : Int32) -> Unit {
  let entry = fixed_table[sym]
  bw.bits(entry >> 5, entry & 31)
}

///|
fn emit_match(bw : BitWriter, len : Int32, dist : Int32) -> Unit {
  let li = length_index(len)
  emit(bw, 257 + li)
  if length_extra[li] > 0 {
    bw.bits(len - length_base[li], length_extra[li])
  }
  let dc = distance_index(dist)
  // In a fixed block every distance code is five bits wide.
  bw.bits(fixed_distance[dc], 5)
  if dist_extra[dc] > 0 {
    bw.bits(dist - dist_base[dc], dist_extra[dc])
  }
}

// ------------------------------------------------------------------ the reader

///|
/// Where the decoder is inside the stream.
priv enum Stage {
  Header
  Tables
  TableWidths
  TableBody
  Stored
  Compressed
  Done
}

///|
/// Decompress a raw DEFLATE stream a piece at a time.
///
/// `push` takes whatever has arrived and hands back whatever it decoded;
/// `finish` says no more is coming, and it is an error for the stream to be
/// unfinished when it is called. Between calls the reader holds the input it
/// has not got to yet and nothing else — a response body can be decompressed
/// as it downloads, without the whole of it, or of the output, being held.
///
/// The one-shot [`inflate`] is this reader fed once and finished.
struct Reader {
  br : BitReader
  mut stage : Stage
  mut final_block : Bool
  mut lit : Huffman
  mut dist : Huffman
  /// The nineteen code-length widths, three bits each.
  mut widths : FixedArray[Int32]
  mut nwidths : Int32
  /// The dynamic table under construction: the literal/length widths, then the
  /// distance widths.
  mut lit_widths : FixedArray[Int32]
  mut dist_widths : FixedArray[Int32]
  mut nlit : Int32
  mut ndist : Int32
  mut code_len : Huffman
  /// How far the table under construction has got.
  mut at : Int32
  /// A stored block's payload still to copy.
  mut stored_left : Int32
  /// Whether that block was empty, which is what a synchronising flush ends a
  /// message with.
  mut stored_empty : Bool
  /// Whether the caller is decoding one message and expects it to end at a
  /// synchronising flush.
  mut boundary : Bool
  /// Set when that flush has just been consumed.
  mut synced : Bool
  limit : Int32
  /// The window the stream was compressed with, in bytes — a power of two from
  /// 256 (2^8) to 32 KiB (2^15), the range the WebSocket `permessage-deflate`
  /// extension negotiates. That much output is kept between calls, and a
  /// back-reference past it is refused rather than read from stale output.
  window : Int32
  mut at_end : Bool
  /// Output already handed back, kept as far as a back-reference reaches.
  mut history : Array[Byte]
  /// Output decoded since the last take, in a buffer of its own: a decoder that
  /// pushes every byte through a growable array pays a call and a capacity check
  /// for each one, and there are a great many bytes.
  mut out : FixedArray[Byte]
  mut produced : Int32
}

///|
/// Decompress a raw DEFLATE stream a piece at a time.
///
/// `window` is the size the stream was compressed with, a power of two from 256
/// bytes (2^8) to 32 KiB (2^15) — the range the WebSocket `permessage-deflate`
/// extension negotiates. The reader keeps that much of the output between calls,
/// and a back-reference past it is refused rather than guessed at. `limit` bounds
/// the output.
pub fn Reader::new(limit? : Int32, window~ : Int32 = 32768) -> Reader {
  window_bits_of(window)
  {
    br: BitReader::new(),
    stage: Header,
    final_block: false,
    lit: fixed_litlen,
    dist: fixed_dist,
    widths: FixedArray::make(19, 0),
    nwidths: 0,
    lit_widths: FixedArray::make(1, 0),
    dist_widths: FixedArray::make(1, 0),
    nlit: 0,
    ndist: 0,
    code_len: fixed_dist,
    at: 0,
    stored_left: -1,
    stored_empty: false,
    boundary: false,
    synced: false,
    limit: match limit {
      Some(n) => n
      None => -1
    },
    window,
    at_end: false,
    history: [],
    out: FixedArray::make(4096, b'\x00'),
    produced: 0,
  }
}

///|
/// Feed a chunk, take the bytes it decoded to.
pub fn Reader::push(
  self : Reader,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  self.br.push(data)
  self.decode()
  self.take()
}

///|
/// Input handed to the reader that the DEFLATE stream did not use, and the
/// reader's buffer emptied.
///
/// A container that wraps DEFLATE needs this. The reader stops the moment the
/// last block ends, so a gzip trailer or a second member is still sitting in
/// the buffer — and the container is the only thing that knows what to do with
/// it. `gunzip` takes its eight-byte trailer from here.
pub fn Reader::rest(self : Reader) -> Bytes {
  // A look-ahead may have pulled whole bytes into the accumulator, and a trailer
  // is exactly the kind of thing that lives there: the reader stopped the moment
  // the last block ended, without consuming them. Handing them back first is what
  // makes this answer complete.
  self.br.align()
  let out : Array[Byte] = []
  for i in self.br.pos..<self.br.buf.length() {
    out.push(self.br.buf[i])
  }
  self.br.buf = []
  self.br.pos = 0
  Bytes::from_array(out)
}

///|
/// Whether the last block has been read, which is what a container checks
/// before it looks for a trailer.
pub fn Reader::done(self : Reader) -> Bool {
  self.stage is Done
}

///|
/// Decode one message, which ends at a `Z_SYNC_FLUSH`.
///
/// This is the receiving half of `Writer::flush`: the bytes up to and
/// including the empty stored block are consumed, what they decoded is handed
/// back, and the reader keeps its window — so the next message may refer back
/// into this one, which is what a persistent context buys on a connection that
/// sends many small messages. A message that ends anywhere else is refused, and
/// the offset says where.
///
/// A receiver that wants the other convention, no context carried over, calls
/// `reset` between messages.
pub fn Reader::flush(
  self : Reader,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  guard !self.at_end else { abort("deflate: the reader is finished") }
  self.br.push(data)
  self.boundary = true
  self.synced = false
  let was_at_end = self.at_end
  self.at_end = true
  self.decode()
  self.at_end = was_at_end
  self.boundary = false
  if !self.synced {
    raise @moonzip.Truncated(at=self.br.at())
  }
  self.synced = false
  self.take()
}

///|
/// Forget the window, so that the next message is read as a stream of its own.
///
/// Only meaningful at a message boundary, which is where `flush` leaves
/// the reader: the bit state is empty there, because a synchronising flush ends on
/// a byte boundary.
pub fn Reader::reset(self : Reader) -> Unit {
  guard !self.at_end else { abort("deflate: the reader is finished") }
  self.history = []
  self.br.acc = 0UL
  self.br.held = 0
  self.stored_left = -1
  self.stored_empty = false
}

///|
/// Say the stream is complete. An unfinished block is a truncated stream.
pub fn Reader::finish(self : Reader) -> Bytes raise @moonzip.Refused {
  self.at_end = true
  self.decode()
  if self.stage is Done {
    self.take()
  } else {
    raise @moonzip.Truncated(at=self.br.at())
  }
}

///|
fn Reader::take(self : Reader) -> Bytes {
  let made = Bytes::from_array(self.out[0:self.produced])
  self.produced = 0
  // A back-reference may reach 32 KiB back, and those bytes have already been
  // handed to the caller — so that much of what is leaving is kept, exactly as
  // the writer keeps its window. Everything else is the caller's.
  //
  // What is kept is the *tail*, not the whole output: a push that decodes a
  // megabyte used to copy all of it into the history one byte at a time, which
  // doubled the cost of a decode and bought nothing — the bytes before the
  // window are bytes no back-reference can name.
  let total = self.history.length() + made.length()
  let want = if total > self.window { self.window } else { total }
  let start = total - want
  let held = self.history.length()
  let kept : Array[Byte] = Array::make(want, b'\x00')
  for i in 0..<want {
    let at = start + i
    kept[i] = if at < held { self.history[at] } else { made[at - held] }
  }
  self.history = kept
  made
}

///|
/// Fold one byte of output in, refusing to pass the caller's bound. A
/// compressed stream says nothing about how far it expands, so a reader
/// handling input from elsewhere says how much it is prepared to hold.
fn Reader::push_out(self : Reader, byte : Byte) -> Unit raise @moonzip.Refused {
  if self.limit >= 0 && self.total() >= self.limit {
    raise @moonzip.Exceeded(limit=self.limit)
  }
  self.grow(1)
  self.out.unsafe_set(self.produced, byte)
  self.produced = self.produced + 1
}

///|
/// Room for `want` more bytes of output, doubling the buffer when there is not.
fn Reader::grow(self : Reader, want : Int32) -> Unit {
  let need = self.produced + want
  if need > self.out.length() {
    let mut size = if self.out.length() > 0 { self.out.length() } else { 4096 }
    while size < need {
      size = size * 2
    }
    let next = FixedArray::make(size, b'\x00')
    next.unsafe_blit(0, self.out, 0, self.produced)
    self.out = next
  }
}

///|
/// How much has been decoded in total: what is kept, plus what is waiting to be
/// taken. A back-reference is measured against this, because it reaches back
/// into output that has already left.
fn Reader::total(self : Reader) -> Int32 {
  self.history.length() + self.produced
}

///|
/// One byte of the output so far, wherever it currently lives.
fn Reader::byte_at(self : Reader, i : Int32) -> Byte {
  if i < self.history.length() {
    self.history[i]
  } else {
    self.out.unsafe_get(i - self.history.length())
  }
}
