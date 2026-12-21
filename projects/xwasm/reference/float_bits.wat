(module
  (func (export "patterns") (result i32)
    f32.const -0 drop
    f32.const nan:0x400123 drop
    f64.const -0 drop
    f64.const -nan:0x8000000000001 drop
    f64.const -0x1.0000000000001p+0 drop
    i32.const 1))
