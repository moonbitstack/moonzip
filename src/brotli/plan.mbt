///|
/// Read the cheapest path back out of the search, as steps.
///
/// The path is a chain of command ends; a position no command reaches is either
/// past the last command — the trailing literals, which the caller's command
/// writer adds on its own — or a position the walk never needed.
fn Search::path(self : Search, at : Int32) -> Array[Step] {
  let mut end = self.span
  while end > 0 && self.take[end] == 0 {
    end -= 1
  }
  let starts : Array[Int32] = []
  let takes : Array[Int32] = []
  let distances : Array[Int32] = []
  let dicts : Array[Int32] = []
  let words : Array[Int32] = []
  let mut pos = end
  while pos > 0 {
    let taken = self.take[pos]
    if taken == 0 {
      break
    }
    starts.push(pos - taken)
    takes.push(taken)
    distances.push(self.dist[pos])
    dicts.push(self.dict[pos])
    words.push(self.word[pos])
    pos = pos - self.insert[pos] - taken
  }
  let steps : Array[Step] = []
  let _ = at
  let mut index = starts.length() - 1
  let mut emitted = 0
  while index >= 0 {
    let start = starts[index]
    let taken = takes[index]
    let dict = dicts[index]
    steps.push({
      insert: start - emitted,
      copy: if dict >= 0 {
        words[index]
      } else {
        taken
      },
      taken,
      distance: distances[index],
      dict,
    })
    emitted = start + taken
    index -= 1
  }
  steps
}

///|
/// The parse, the prices and the parse again.
///
/// Three rounds is what this converges in: the first prices from the greedy
/// parse, the second from a parse that has already moved, and the third changes
/// almost nothing. Every round's result is returned rather than only the last,
/// because the last is not always the smallest — the price model cannot see what
/// the code descriptions cost, and a round that spreads its symbols over more of
/// the alphabet looks cheaper to it than it is.
fn optimal_rounds(
  data : BytesView,
  at : Int32,
  span : Int32,
  reach : Int32,
  depth : Int32,
  dictionary : Bool,
  mode : Int32,
  contexts : Bool,
  insert_offsets : FixedArray[Int32],
  copy_offsets : FixedArray[Int32],
  distance_codes : Distances,
  greedy : Array[Step],
  rounds : Int32,
) -> Array[Array[Step]] {
  let blen = FixedArray::make(span * CANDIDATES, 0)
  let bdist = FixedArray::make(span * CANDIDATES, 0)
  let dwlen = FixedArray::make(span, 0)
  let dtaken = FixedArray::make(span, 0)
  let daddr = FixedArray::make(span, 0)
  gather(
    data, at, span, reach, depth, dictionary, blen, bdist, dwlen, dtaken, daddr,
  )
  let search = Search::new(span)
  // The cost of coding each byte as a literal, accumulated: what a command's
  // insert run adds is one subtraction, and the queue's ordering needs the
  // difference between two of these.
  let lcost = FixedArray::make(span + 1, 0)
  let out : Array[Array[Step]] = []
  let mut steps = greedy
  for _ in 0..<rounds {
    let prices = Prices::of(
      data, at, span, steps, mode, contexts, insert_offsets, copy_offsets, distance_codes,
      reach,
    )
    let mut acc = 0
    for i in 0..<span {
      lcost[i] = acc
      acc += prices.lit[literal_context(data, at + i, mode) * 256 +
        data[at + i].to_int()]
    }
    lcost[span] = acc
    search.reset()
    search.run(
      data, at, prices, lcost, blen, bdist, dwlen, dtaken, daddr, distance_codes,
      reach,
    )
    steps = cheapen(data, at, search.path(at))
    out.push(steps)
  }
  out
}
