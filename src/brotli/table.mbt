///|
/// The same for a run of zeros, in base eight.
fn push_zeros(
  count : Int32,
  symbols : Array[Int32],
  extras : Array[Int32],
) -> Unit {
  let mut left = count
  if left == 11 {
    symbols.push(0)
    extras.push(0)
    left -= 1
  }
  if left < 3 {
    for _ in 0..<left {
      symbols.push(0)
      extras.push(0)
    }
    return
  }
  let deltas : Array[Int32] = []
  left -= 3
  while true {
    deltas.push(left & 7)
    left = left >> 3
    if left == 0 {
      break
    }
    left -= 1
  }
  for i = deltas.length() - 1; i >= 0; i = i - 1 {
    symbols.push(17)
    extras.push(deltas[i])
  }
}

///|
fn write_complex(w : BitWriter, widths : FixedArray[Int32], n : Int32) -> Unit {
  let symbols : Array[Int32] = []
  let extras : Array[Int32] = []
  let mut previous = 8
  let mut i = 0
  while i < n {
    let value = widths[i]
    let mut run = 1
    while i + run < n && widths[i + run] == value {
      run += 1
    }
    if value == 0 {
      push_zeros(run, symbols, extras)
    } else {
      push_repeats(previous, value, run, symbols, extras)
      previous = value
    }
    i += run
  }
  let freq = FixedArray::make(18, 0)
  for k in 0..<symbols.length() {
    freq[symbols[k]] += 1
  }
  let cl_widths = code_lengths(freq, 5)
  // The first positions of the order are the widths a well-filled code rarely
  // needs, so a code that does not use them can say so once instead of eight
  // times.
  let mut skip = 0
  for candidate in [3, 2] {
    let mut zeros = 0
    while zeros < candidate && cl_widths[cl_order[zeros]] == 0 {
      zeros += 1
    }
    if zeros == candidate {
      skip = candidate
      break
    }
  }
  w.put(skip, 2)
  let mut space = 32
  let mut k = skip
  while k < 18 {
    let value = cl_widths[cl_order[k]]
    write_code(w, cl_fixed_widths, cl_fixed_codes, value)
    if value > 0 {
      space -= 32 >> value
      if space == 0 {
        break
      }
    }
    k += 1
  }
  let cl_codes = canonical_codes(cl_widths, 18)
  let mut cl_sole = -1
  let mut cl_distinct = 0
  for i in 0..<18 {
    if cl_widths[i] > 0 {
      cl_sole = i
      cl_distinct += 1
    }
  }
  let _ = cl_sole
  for j in 0..<symbols.length() {
    let symbol = symbols[j]
    if cl_distinct != 1 {
      write_code(w, cl_widths, cl_codes, symbol)
    }
    if symbol == 16 {
      w.put(extras[j], 2)
    } else if symbol == 17 {
      w.put(extras[j], 3)
    }
  }
}
