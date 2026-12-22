;; Store, copy and checksum COUNT words, one every STRIDE bytes, in PAGES pages.
;; The capital words, HALF included (PAGES times 32768), are replaced before assembly. The copy lands three
;; bytes off alignment in the upper half, so it crosses a word boundary.
(module
  (memory PAGES)
  (func (export "work") (result i64) (local $i i32) (local $at i32) (local $sum i64)
    (block $filled
      (loop $fill
        (br_if $filled (i32.ge_u (local.get $i) (i32.const COUNT)))
        (i64.store (i32.mul (local.get $i) (i32.const STRIDE))
          (i64.mul (i64.extend_i32_u (local.get $i)) (i64.const -7046029254386353131)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $fill)))
    (local.set $i (i32.const 0))
    (block $copied
      (loop $copy
        (br_if $copied (i32.ge_u (local.get $i) (i32.const COUNT)))
        (local.set $at (i32.mul (local.get $i) (i32.const STRIDE)))
        (i64.store offset=3 (i32.add (local.get $at) (i32.const HALF)) (i64.load (local.get $at)))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $copy)))
    (local.set $i (i32.const 0))
    (block $summed
      (loop $total
        (br_if $summed (i32.ge_u (local.get $i) (i32.const COUNT)))
        (local.set $at (i32.add (i32.mul (local.get $i) (i32.const STRIDE)) (i32.const HALF)))
        (local.set $sum
          (i64.add (i64.mul (local.get $sum) (i64.const 31)) (i64.load offset=3 (local.get $at))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $total)))
    (local.get $sum)))
