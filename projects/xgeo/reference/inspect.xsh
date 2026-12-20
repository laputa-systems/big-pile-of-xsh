use cell

cli main(input: Path) [fs, error] {
  for line in input.read_lines()? {
    let id = line as Int
    if let Ok(c) = cell.decode(id) {
      var digits = 0
      for digit in c.digits {
        digits = digits * 10 + digit
      }

      print f"{c.resolution} {c.base} {digits}"
    } else {
      print "invalid"
    }
  }
}
