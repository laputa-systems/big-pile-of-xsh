# XSH deficiencies found by xgeo

The admitted pair is XSH/xsht `release-763c36a8c006d6b7c52d57a63076a31ebd8ccd4c`
(x86_64-unknown-linux-musl), recorded in the root lock. The finding was also checked
against `origin/master` `d9f1464a7c30e432b4a80390f427c3c986c0d0d1`, whose registry
has `atan2` as the only inverse trigonometric method. No upstream issue was filed.

## F-01 — Float has no `acos` (missing primitive, low)

- **Expected:** H3 computes the angle from a face center as `acos(1 - sqd * 0.5)`
  (`faceijk.c` `_vec3ToHex2d`). A port can call the same function and get the
  same bits as the C library on the same host.
- **Observed:** `Float` offers `sin`, `cos`, `tan`, `atan2`, `sqrt` and `pow`
  but no `acos`, `asin` or `atan`. `0.5.acos()` fails `xsht check` with
  `check.unknown-method`.
- **Workaround (in `src/cell.xsh`):** `atan2(sqrt((1 - c) * (1 + c)), c)`. It is
  an identity, not the same rounding.
- **Repro:** save as `acos_gap.xsh` and run `xsh acos_gap.xsh`.

  ```xsh
  cli main() [error] {
    let c = 1.0 - 0.20276755026455381 * 0.5
    let r = ((1.0 - c) * (1.0 + c)).sqrt().atan2(c)
    print f"{r}"
  }
  ```

  It prints `0.45419107826253713`. C `acos(c)` on the same host (musl 1.2.6) gives
  `0.45419107826253707`.
- **Effect:** at that radius the point `-9.3183519820071758 -137.90090803558115`
  lands on a different resolution-0 cell than H3: want `8079fffffffffff`, got
  `80a1fffffffffff`. Of 491,152 point-resolution pairs (30,697 points, 16
  resolutions) this is the only mismatch, and it is at resolution 0. The same H3
  source with `acos` replaced by the identity matches all 491,152, so the
  difference is this operation alone. Cell centers match H3 exactly.
  `reference/resolutions.c` excuses that one row by name.
- **Proposed generic contract:** `Float.acos`, `Float.asin` and `Float.atan`
  with the platform libm result, as `atan2` already has. Any geometry, graphics
  or signal-processing consumer that compares against a C reference needs them.
- **After a fix:** call `acos` in `vec3_to_face_ijk`, delete the identity and
  the `FB19_*` exemption in `reference/resolutions.c`, and rerun the corpus.
