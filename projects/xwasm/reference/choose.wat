(module
  (func $choose (param i32) (result i64) (local i64)
    i64.const 4294967297 local.set 1 local.get 1
    i64.const -4294967298 local.get 0 select local.tee 1 drop local.get 1)
  (func (export "zero") (result i64) i32.const 0 call $choose)
  (func (export "one") (result i64) i32.const 1 call $choose))
