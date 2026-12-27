///|
/// Compress into a DEFLATE stream a piece at a time.
///
/// The point of the streaming writer is that a body need not be held to be
/// compressed: `push` takes whatever has arrived and hands back whatever is
/// ready, and the only thing kept between calls is the last 32 KiB — the
/// window, which is as far back as a back-reference may reach. A block is
/// emitted every 32 KiB of input, and matches may reach back across block
/// boundaries into the retained window, exactly as they would in a stream
/// written in one piece.
///
/// The stream is not finished until `finish` is called: that is what writes the
/// last block, and a caller who stops pushing without it has an unterminated
/// stream.
///
/// `window` bounds how far a back-reference may reach; for a stream the other end
/// will read with a smaller window, set it to match. `limit` bounds how much
/// output the writer may produce — a message that would take the stream past it is
/// refused rather than expanded, so a caller that pushes a large body and a tight
/// budget stops at the block that crosses it.
struct Writer {
  bw : BitWriter
  /// The retained window followed by the input not yet emitted.
  mut buf : Array[Byte]
  /// Everything before this offset is already in the output.
  mut from : Int32
  window : Int32
  finder : Finder
  blocks : Blocks
  strategy : Strategy
  /// The most output the caller will accept, or -1 for no bound. A message that
  /// would take the stream past it is refused rather than expanded first.
  limit : Int32
  /// Output handed back so far, against which the limit is measured.
  mut produced : Int32
  mut closed : Bool
}

///|
pub fn Writer::new(
  level~ : Int32 = 6,
  window~ : Int32 = 32768,
  chain? : Int32,
  blocks~ : Blocks = Auto,
  strategy~ : Strategy = Greedy,
  limit? : Int32,
) -> Writer {
  guard level >= 0 && level <= 9 else {
    abort("deflate: level \{level} is not between 0 and 9")
  }
  window_bits_of(window)
  let (good, nice, standard) = settings_for(level)
  let finder = {
    depth: match chain {
      Some(given) => given
      None => standard
    },
    nice,
    good,
  }
  {
    bw: BitWriter::new(),
    buf: [],
    from: 0,
    window,
    finder,
    // A level of zero is "do not compress", and the block choice has nothing
    // to decide in that case.
    blocks: if level == 0 {
      Stored
    } else {
      blocks
    },
    strategy,
    limit: match limit {
      Some(n) => n
      None => -1
    },
    produced: 0,
    closed: false,
  }
}

///|
/// Feed a chunk, take the compressed bytes it produced.
///
/// The bytes come back a block at a time, and each is measured against the
/// budget before the next block is even parsed — so a large body and a tight
/// `limit` stop at the block that crosses it, without the rest of the input being
/// expanded first. Over the budget raises `Exceeded`.
pub fn Writer::push(
  self : Writer,
  data : BytesView,
) -> Bytes raise @moonzip.Refused {
  guard !self.closed else { abort("deflate: the writer is finished") }
  for b in data {
    self.buf.push(b)
  }
  let out : Array[Byte] = []
  while self.buf.length() - self.from >= chunk {
    emit_block(
      self.bw,
      self.buf,
      Bytes::from_array(self.buf[:]),
      self.from,
      self.from + chunk,
      self.window,
      self.finder,
      self.blocks,
      self.strategy,
      false,
    )
    self.from += chunk
    self.retain()
    let made = self.bw.take()
    self.produced += made.length()
    if self.limit >= 0 && self.produced > self.limit {
      raise @moonzip.Exceeded(limit=self.limit)
    }
    for b in made {
      out.push(b)
    }
  }
  Bytes::from_array(out)
}

///|
/// Keep the window and drop the history before it.
fn Writer::retain(self : Writer) -> Unit {
  let drop_to = self.from - self.window
  if drop_to > 0 {
    let kept : Array[Byte] = []
    for i in drop_to..<self.buf.length() {
      kept.push(self.buf[i])
    }
    self.buf = kept
    self.from = self.window
  }
}

///|
/// Finish the stream: the last block, and the last bytes of it. Nothing may be
/// pushed afterwards.
///
/// The bytes handed back are measured against the budget; over it raises
/// `Exceeded`.
pub fn Writer::finish(self : Writer) -> Bytes raise @moonzip.Refused {
  if !self.closed {
    self.closed = true
    emit_block(
      self.bw,
      self.buf,
      Bytes::from_array(self.buf[:]),
      self.from,
      self.buf.length(),
      self.window,
      self.finder,
      self.blocks,
      self.strategy,
      true,
    )
  }
  let made = self.bw.finish()
  self.produced += made.length()
  if self.limit >= 0 && self.produced > self.limit {
    raise @moonzip.Exceeded(limit=self.limit)
  }
  made
}

///|
/// End the message here, without ending the stream: `Z_SYNC_FLUSH`.
///
/// What has arrived is compressed and handed back, the bit state is padded to a
/// byte boundary, and an empty stored block closes the message — the four bytes
/// `00 00 FF FF` a synchronising flush is. Nothing is finished: the writer still
/// holds its window, so the next message may reach back into this one, and
/// `finish` may still be called at the end of the last one.
///
/// A sender that wants the other convention — no context carried between
/// messages — calls `reset` after this.
///
/// The bytes handed back are measured against the budget; over it raises
/// `Exceeded`.
pub fn Writer::flush(self : Writer) -> Bytes raise @moonzip.Refused {
  guard !self.closed else { abort("deflate: the writer is finished") }
  if self.buf.length() > self.from {
    // Everything that has arrived becomes a block of its own, because a flush is
    // defined as ending the current block. The window is kept, so this block
    // still matches against what came before the message boundary.
    emit_block(
      self.bw,
      self.buf,
      Bytes::from_array(self.buf[:]),
      self.from,
      self.buf.length(),
      self.window,
      self.finder,
      self.blocks,
      self.strategy,
      false,
    )
    self.from = self.buf.length()
    self.retain()
  }
  self.bw.sync()
  let made = self.bw.take()
  self.produced += made.length()
  if self.limit >= 0 && self.produced > self.limit {
    raise @moonzip.Exceeded(limit=self.limit)
  }
  made
}

///|
/// Forget the window, so that the next message is compressed as a stream of its
/// own. The output is unchanged in kind — it is the same bytes a fresh writer
/// would have produced for the next message — and the cost of the next message's
/// first block goes up by everything it could have matched against this one.
///
/// Only meaningful at a message boundary, which is where a flush has left the bit
/// state: calling it mid-message would leave the stream carrying a partial byte.
pub fn Writer::reset(self : Writer) -> Unit {
  guard !self.closed else { abort("deflate: the writer is finished") }
  self.buf = []
  self.from = 0
}

///|
/// How much input a streaming writer holds before emitting a block.
let chunk : Int32 = 32768

// ------------------------------------------------------------ the block writer

///|
/// Emit one block covering `buf[from:]`, in whichever form `blocks` allows.
fn emit_block(
  bw : BitWriter,
  buf : Array[Byte],
  words : BytesView,
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
  blocks : Blocks,
  strategy : Strategy,
  last : Bool,
) -> Unit {
  let (lens, dists) = parse(buf, words, from, to, window, finder, strategy)
  match blocks {
    Fixed => write_fixed(bw, lens, dists, last)
    Dynamic => write_dynamic(bw, lens, dists, last)
    Stored => write_stored(bw, buf, from, to, last)
    Auto => {
      // The dynamic candidate is written out to be measured, and written again
      // only if it won — a block's bits are the same wherever it starts, but
      // its bytes are not, so the winner has to be emitted in place.
      let probe = BitWriter::new()
      write_dynamic(probe, lens, dists, last)
      let fixed = fixed_cost(lens, dists)
      let stored = stored_cost(to - from)
      if probe.count < fixed && probe.count < stored {
        bw.append(probe)
      } else if fixed <= stored {
        write_fixed(bw, lens, dists, last)
      } else {
        write_stored(bw, buf, from, to, last)
      }
    }
  }
}

///|
/// The parse, one entry per token, a literal as a zero length with its byte in
/// the distance slot, a match as its length and distance. The tokens are kept
/// rather than emitted on the fly because the writer measures a candidate block
/// before it commits to one, and measuring means walking the tokens twice.
///
/// `Greedy` runs the walk as it has always done. `LongMatch` runs it a few more
/// times, each one pricing a copy at what the block's own codes charge for it and
/// keeping the parse that comes out smallest — which is where a longer match is
/// paid for rather than taken.
fn parse(
  buf : Array[Byte],
  words : BytesView,
  from : Int32,
  to : Int32,
  window : Int32,
  finder : Finder,
  strategy : Strategy,
) -> (Array[Int32], Array[Int32]) {
  let base = greedy_parse(buf, words, from, to, window, finder)
  if strategy is Greedy {
    return base
  }
  if to - from <= 0 || to - from > opt_block_limit {
    return base
  }
  let opt = optimal(buf, from, to, window, finder, base)
  if strategy is Optimal {
    return pick_smaller(base, opt)
  }
  opt
}
