;; Globals, tables, call_indirect, data segments, a start function, br_table
;; and memory.grow. reference/execution.sh runs this module with WABT and xwasm.
(module
  (type $unary (func (param i32) (result i32)))
  (type $same (func (param i32) (result i32)))
  (type $constant (func (result i64)))
  (type $pair (func (result i32 i64)))

  (memory (export "memory") 1 3)
  (table $main (export "main") 6 funcref)
  (table $other 3 10 funcref)

  (global $counter (mut i32) (i32.const -5))
  (global $wide (mut i64) (i64.const 0x7fffffffffffffff))
  (global $fixed (export "fixed") i64 (i64.const -2))
  (global $single (mut f32) (f32.const -0.0))
  (global $double f64 (f64.const 1.5))

  (elem (i32.const 0) $double-it $negate)
  (elem (i32.const 1) $square $big)            ;; slot 1 is written twice
  (elem (table $other) (i32.const 2) func $big)
  (elem (i32.const 6))                         ;; empty, exactly at the end

  (data (i32.const 0) "\01\02\03\04\05\06\07\08\09")
  (data (i32.const 6) "\ff\fe\fd")              ;; overlaps the first segment
  (data (i32.const 508) "across a chunk")
  (data (i32.const 65535) "\80")
  (data (i32.const 65536) "")

  (start $begin)
  (func $begin
    (global.set $counter (i32.add (global.get $counter) (i32.const 105)))
    (i32.store (i32.const 1024) (call_indirect (type $unary) (i32.const 21) (i32.const 0))))

  (func $double-it (type $unary) (i32.mul (local.get 0) (i32.const 2)))
  (func $negate (type $unary) (i32.sub (i32.const 0) (local.get 0)))
  (func $square (type $same) (i32.mul (local.get 0) (local.get 0)))
  (func $big (type $constant) (i64.const 0x123456789abcdef0))

  (func (export "after-start") (result i32 i32) (global.get $counter) (i32.load (i32.const 1024)))
  (func (export "count") (result i32)
    (global.set $counter (i32.add (global.get $counter) (i32.const 1)))
    (global.get $counter))
  (func (export "count-again") (result i32) (call $bump) (call $bump) (global.get $counter))
  (func $bump (global.set $counter (i32.mul (global.get $counter) (i32.const 3))))
  (func (export "count-then-trap") (global.set $counter (i32.const 77)) (unreachable))
  (func (export "write-before-a-trap-is-kept") (result i32) (global.get $counter))
  (func (export "wide") (result i64)
    (global.set $wide (i64.add (global.get $wide) (i64.const 1)))
    (global.get $wide))
  (func (export "fixed-value") (result i64) (global.get $fixed))
  (func (export "single-bits") (result i32) (i32.reinterpret_f32 (global.get $single)))
  (func (export "double-bits") (result i64) (i64.reinterpret_f64 (global.get $double)))

  (func (export "indirect-first") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const 0)))
  (func (export "indirect-equal-type") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const 1)))
  (func (export "indirect-other-table") (result i64) (call_indirect $other (type $constant) (i32.const 2)))
  (func (export "indirect-mismatch") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const 2)))
  (func (export "indirect-empty-slot") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const 3)))
  (func (export "indirect-past-end") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const 6)))
  (func (export "indirect-negative") (result i32) (call_indirect (type $unary) (i32.const 9) (i32.const -1)))
  (func (export "indirect-other-past-end") (result i64) (call_indirect $other (type $constant) (i32.const 3)))

  (func (export "data-first") (result i64) (i64.load (i32.const 0)))
  (func (export "data-overlap") (result i32) (i32.load (i32.const 5)))
  (func (export "data-across") (result i64) (i64.load (i32.const 508)))
  (func (export "data-tail") (result i64) (i64.load (i32.const 516)))
  (func (export "data-last") (result i32) (i32.load8_s (i32.const 65535)))

  (func $pick (param i32) (result i32)
    (block $c (block $b (block $a
      (br_table $a $b $c $a (local.get 0)))
      (return (i32.const 10)))
      (return (i32.const 20)))
    (i32.const 30))
  (func (export "br-table") (result i32 i32 i32 i32 i32)
    (call $pick (i32.const 0)) (call $pick (i32.const 1)) (call $pick (i32.const 2))
    (call $pick (i32.const 3)) (call $pick (i32.const -1)))
  (func (export "br-table-value") (result i32)
    (block $out (result i32)
      (i32.add (i32.const 100)
        (block $in (result i32) (br_table $in $out (i32.const 7) (i32.const 1))))))
  (func (export "br-table-loop") (result i32) (local $n i32)
    (block $done
      (loop $again
        (local.set $n (i32.add (local.get $n) (i32.const 1)))
        (br_table $again $done (i32.ge_u (local.get $n) (i32.const 5)))))
    (local.get $n))

  (func (export "size") (result i32) (memory.size))
  (func (export "grown-page-traps-first") (result i32) (i32.load (i32.const 65536)))
  (func (export "grow-zero") (result i32) (memory.grow (i32.const 0)))
  (func (export "grow") (result i32 i32) (memory.grow (i32.const 1)) (memory.size))
  (func (export "grown-page-is-zero") (result i32) (i32.load (i32.const 65536)))
  (func (export "grown-page-stores") (result i64)
    (i64.store (i32.const 131064) (i64.const -3)) (i64.load (i32.const 131064)))
  (func (export "grow-past-maximum") (result i32 i32) (memory.grow (i32.const 2)) (memory.size))
  (func (export "grow-by-minus-one") (result i32) (memory.grow (i32.const -1)))
  (func (export "grow-to-maximum") (result i32 i32) (memory.grow (i32.const 1)) (memory.size))
  (func (export "past-maximum-traps") (result i32) (i32.load (i32.const 196605))))
