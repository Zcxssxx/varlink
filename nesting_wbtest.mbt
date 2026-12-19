///|
test "deeply mixed records, dictionaries, arrays and optional fields unwind in order" {
  let depth = 1024
  let body = "?[]?[string](item:".repeat(depth) +
    "(red,green)" +
    ")".repeat(depth)
  let schema = parse(
    "interface deep.test\ntype Box(value:" + body + ",count:int)",
  )
  guard schema.members.get("Box") is Some(Type(Record(fields))) else {
    fail("missing type")
  }
  assert_true(fields.get("count") is Some(Integer))
  let mut item = fields["value"]
  for i in 0..<depth {
    guard item is Nullable(Sequence(Nullable(Dictionary(Record(level))))) else {
      fail("bad layer \{i}")
    }
    item = level["item"]
  }
  guard item is Choice(tags) else { fail("missing enum") }
  assert_eq(tags, ["red", "green"])
}

///|
test "incomplete descriptions return a line number at any nesting depth" {
  let source = "interface deep.test\nmethod Check(\n value:" + "[]".repeat(4096)
  for tail in ["", "(", "?", "??int", "int", "(a,b", "(a: int, a:string)"] {
    let line = try {
      ignore(parse(source + tail))
      0
    } catch {
      InvalidDefinition(n, _) => n
    }
    assert_eq(line, 3)
  }
}

///|
test "nested declarations keep sibling fields and enum order" {
  let schema = parse(
    (
      #|# Service
      #|interface deep.test
      #|# Query
      #|method Get(a: (x: (i: int), y: (z: []string)), b: (yes, no)) -> (result: [string]())
    ),
  )
  guard schema.members.get("Get") is Some(Method(input, output)) else {
    fail("missing method")
  }
  assert_eq(schema.description, "Service\n")
  assert_eq(schema.docs["Get"], "Query\n")
  assert_eq(
    schema.invalid(input, {
      "a": { "x": { "i": 1 }, "y": { "z": ["k"] } },
      "b": "yes",
    }),
    None,
  )
  assert_eq(
    schema.invalid(input, {
      "a": { "x": { "i": 1 }, "y": { "z": [false] } },
      "b": "yes",
    }),
    Some("a.y.z[0]"),
  )
  assert_eq(schema.invalid(output, { "result": { "x": {} } }), None)
}
