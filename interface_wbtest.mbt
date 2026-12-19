///|
fn reject(s : String) -> Unit raise {
  let result = Ok(parse(s)) catch { e => Err(e) }
  match result {
    Ok(_) => fail("unexpectedly accepted " + s)
    Err(InvalidDefinition(line, _)) => assert_true(line > 0)
  }
}

// Input vectors from libvarlink/lib/test-interface.c (Apache-2.0).

///|
test "interface labels including the C concatenation and its individual parts" {
  for
    name in [
      "a.b", "a.b.c", "a1.b1.c1", "a1.b--1.c--1", "a--1.b--1.c--1", "a.21.c", "a.1",
      "a.0.0AbC.0.0a.AbC.0a.0.AbC", "a.0.0", "AbC.0.0", "a.AbC.0", "a.0.AbC",
    ] {
    assert_eq(parse("interface " + name + "\n#...--.?").name, name)
  }
  for
    name in [
      "ab", ".a.b.c", "a.b.c.", "a..b.c", "1.b.c", "8a.0.0", "-a.b.c", "a.b.c-",
      "a.b-.c-", "a.-b.c-", "a.-.c", "a.*.c", "a.?",
    ] {
    reject("interface " + name)
  }
}

///|
test "method names and repeated declarations" {
  for name in ["A", "AFoo", "A565465"] {
    assert_true(
      parse("interface a.b\nmethod " + name + "() -> ()").members.contains(name),
    )
  }
  for name in ["a", "5a", "_a"] {
    reject("interface a.b\nmethod " + name + "() -> ()")
  }
  reject("interface a.b\nmethod A() -> ()\nmethod A() -> ()\n")
  reject(
    "interface a.b\nmethod A(\n one: string,\n two: string,\n two: string\n) -> ()\n",
  )
}

///|
test "declarations require literal record or enum syntax" {
  for
    body in [
      "typeFoo()", "error Foo\n", "method Foo() -> string", "method Foo int -> ()",
      "type Bar ()\nmethod Foo Bar -> ()", "type Foo string",
    ] {
    reject("interface com.example.test\n" + body)
  }
}

///|
test "adjacent documentation survives, detached and trailing comments do not" {
  let a = parse(
    "# A comment\n\n# Description\n# Second line\ninterface com.example.foo\n\n# A type\ntype A (one: int)\n# A method\nmethod Foo () -> ()\n",
  )
  assert_eq(a.description, "Description\nSecond line\n")
  assert_eq(a.docs["A"], "A type\n")
  assert_eq(a.docs["Foo"], "A method\n")
  let b = parse(
    "# A comment\n\ninterface com.example.foo # trailing doesn't count\ntype A (one: int)\n",
  )
  assert_eq(b.description, "")
  assert_true(b.docs.is_empty() && b.members.contains("A"))
}

///|
test "description round trips in declaration order" {
  for
    s in [
      "interface com.example.test\n", "# A test interface.\n#\n# It makes testing easy.\ninterface com.example.test\n\n# Foo\ntype Foo (one: string, two: bool)\n\nmethod Bar() -> (status: int)\n\n# Baz\n# Baz is described in more detail.\ntype Baz (baz: bool)\n",
    ] {
    let i = parse(s)
    assert_eq(i.source, s)
    if !i.members.is_empty() {
      assert_eq(i.members.keys().to_array(), ["Foo", "Bar", "Baz"])
    }
  }
}

///|
test "static constraints and forward type references" {
  for
    body in [
      "type X (_a:int)", "type X (a_:int)", "type X (a__b:int)", "type X (0x:bool)",
      "type X (a,a)", "error E () error E ()", "type T () type T ()", "type X () error X ()",
      "error bad ()", "type bad ()", "method Bad_name()->()", "method A(a,b)->()",
      "method A()->(x)", "error E (a,b)", "error E (bad:[]?[string]Missing)", "type A(x:Aa) method Aa()->()",
      "type A(x:??string)", "type A(x:[int]int)", "type A (x:bool,)", "type X []int",
      "type X ?()", "method A(x:)->()",
    ] {
    reject("interface a.b\n" + body)
  }
  for
    s in [
      "", "a.b", "interface a.-b", "interface a-.b", "interface a.b_", "interface a.中文",
    ] {
    reject(s)
  }
  ignore(
    parse(
      "interface a.b\r\nmethod M(a: ?[]?[string]Color) -> (b: Node)\ntype Color(red,green)\ntype Node(next:?Node)",
    ),
  )
}
