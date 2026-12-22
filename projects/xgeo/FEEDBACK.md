# XSH deficiencies found by xgeo

The admitted pair is XSH/xsht `release-fefd597571d17aa6b399dda961c5e9b18d4ad4ab`
(x86_64-unknown-linux-musl), recorded in the root lock.

## F-01 — Float has no `acos` (missing primitive, low)

Closed. Fixed in [XSH #968](https://github.com/laputa-systems/xsh/pull/968) (`Float.acos`,
`Float.asin`, `Float.atan`) and [XSH #969](https://github.com/laputa-systems/xsh/pull/969)
(one ulp of native inverse trigonometric rounding allowed), released in `79e4386f`.

- **Expected:** H3 computes the angle from a face center as `acos(1 - sqd * 0.5)`
  (`faceijk.c` `_vec3ToHex2d`) and the gnomonic radius with `atan`. A port can call
  the same functions and get the same bits as the C library on the same host.
- **Observed on `6c3cd5e9`:** `Float` offered `sin`, `cos`, `tan`, `atan2`, `sqrt` and
  `pow` but no `acos`, `asin` or `atan`. `0.5.acos()` failed `xsht check` with
  `check.unknown-method`. The `atan2` identity
  `atan2(sqrt((1 - c) * (1 + c)), c)` is not the same rounding: for
  `c = 1.0 - 0.20276755026455381 * 0.5` it gave `0.45419107826253713` where C
  `acos(c)` (musl 1.2.6) gives `0.45419107826253707`.
- **Effect:** the point `-9.3183519820071758 -137.90090803558115` landed on
  `80a1fffffffffff` at resolution 0 where H3 returns `8079fffffffffff`. Of 491,152
  point-resolution pairs this was the only mismatch, and `reference/resolutions.c`
  excused that one row by name.
- **Consumed:** `vec3_to_face_ijk` calls `acos` and `face_ijk_to_vec3` calls
  `atan`; the identity and the `FB19_*` exemption are deleted. On x86_64 Alpine
  (musl 1.2.6) with `79e4386f` the H3 comparison matches 27,152 of 27,152 at
  resolutions 0 through 15 and 491,152 of 491,152 on the larger corpus, with no
  excused row. Other platforms' libm may differ by the one ulp that #969 allows;
  no such row has been observed, and the comparison has run only on this host.

## F-02 — `Ok` and `Err` ignore the other operand of `==` (inference, low)

Open, on `fefd5975` (x86_64 Linux musl). The other operand of `==` gives an expected type
to `.Variant`, but not to `Ok(value)` or `Err(.Variant)`.

```xsh
enum Fault { Bad }

pure half(n: Int) -> Result[Int, Fault] {
  fail .Bad when n % 2 == 1
  Ok(n / 2)
}

let expected = 2
print f"{half(4) == Ok(expected)}"
```

- **Expected:** prints `true`.
- **Observed:** `check.type-mismatch: expected Result[Int, Fault], found Result[Int, Error]`.
  `half(3) == Err(.Bad)` fails with `check.inferred-variant`.
- **Need:** a test cannot compare a fallible function with a computed value directly.
  `half(4) is Ok(expected)` is rejected by design because patterns do not bind names, and
  `half(4)?` cannot propagate `Fault` from a `test`. `tests/hierarchy_test.xsh` uses
  `(half(4) ?? -1) == expected`. An annotated local also works.

## F-03 — `xsht fmt` wraps enum variants at four spaces (tooling, low)

Open, on `fefd5975`. An enum too long for one line is wrapped with four spaces, while records,
calls, lists and blocks use two. `CellError` in `src/cell.xsh` shows it. The enums in the XSH
repository's own `showcase` look the same, so this may be intended.
