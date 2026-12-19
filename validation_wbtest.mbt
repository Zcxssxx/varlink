///|
test "nullable absence, explicit null, nested enum and empty record set" {
  let i = parse(
    "interface a.b\ntype T(x:?string,y:?[](v:int),z:?[]?[string](a,b),set:[string]())",
  )
  let good : Array[Json] = [
    { "set": {} },
    { "x": null, "y": null, "z": null, "set": { "a": {}, "b": {} } },
    { "x": "ok", "y": [{ "v": 1 }], "z": [null, { "k": "a" }], "set": {} },
  ]
  for v in good {
    assert_eq(i.invalid(Named("T"), v), None)
  }
  let bad : Array[Json] = [
    { "set": [] },
    { "set": { "a": true } },
    { "set": { "a": { "b": 1 } } },
    { "set": null },
    { "set": {}, "extra": 1 },
    { "x": false, "set": {} },
    { "y": [null], "set": {} },
    { "z": [{ "k": "c" }], "set": {} },
    { "z": [{ "k": null }], "set": {} },
  ]
  for v in bad {
    assert_true(i.invalid(Named("T"), v) is Some(_))
  }
  assert_eq(i.invalid(Named("T"), bad[7]), Some("z[0][k]"))
}

///|
test "object, any, numeric and required field distinctions" {
  let i = parse("interface a.b\ntype T(a:any,o:object,n:int,f:float,ok:bool)")
  assert_eq(
    i.invalid(Named("T"), {
      "a": [true],
      "o": { "x": null },
      "n": 3,
      "f": 2,
      "ok": false,
    }),
    None,
  )
  assert_eq(i.invalid(Named("T"), { "a": true }), Some("o"))
  assert_true(i.invalid(Anything, null) is Some(_))
  assert_true(i.invalid(Foreign, []) is Some(_))
  assert_true(i.invalid(Integer, 1.5) is Some(_))
  assert_true(i.invalid(Integer, true) is Some(_))
  assert_true(i.invalid(Floating, "2") is Some(_))
  assert_true(i.invalid(Boolean, 0) is Some(_))
}
