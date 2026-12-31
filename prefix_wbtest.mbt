///|
test "container tokens stay intact across field whitespace and nested valid types" {
  let schema = parse(
    (
      #|interface example.prefix
      #|# A comment may mention [ ] or [ string ].
      #|type Item (id: int)
      #|method Read(
      #|  items: []int,
      #|  index: [string]int,
      #|  labels: [string](),
      #|  tree: ?[]?[string]Item
      #|) -> (entries: [string][]Item)
    ),
  )
  guard schema.members.get("Read") is Some(Method(input, output)) else {
    fail("missing method")
  }
  assert_eq(
    schema.invalid(input, {
      "items": [1, 2],
      "index": { "a": 1 },
      "labels": { "a": {} },
      "tree": [null, { "x": { "id": 1 } }],
    }),
    None,
  )
  assert_eq(schema.invalid(output, { "entries": { "k": [{ "id": 2 }] } }), None)
}

///|
test "array and dictionary tokens cannot contain spaces, comments or line breaks" {
  for
    t in [
      "[ ]int", "[ string ]int", "[ string]int", "[string ]int", "[\t]int", "[\r\n]string",
      "[\u{00A0}]string", "[string\u{3000}]int", "[# gap\n]int", "[string# gap\n]int",
      "[\nstring]int", "?[]?[ string]Item", "[string][ ]Item", "[ string ]()",
    ] {
    let header = "interface example.prefix\ntype Item (id:int)\n"
    for
      body in [
        "type Box(value:" + t + ")",
        "method Read(a:" + t + ")->()",
        "method Read()->(a:" + t + ")",
        "error Bad(value:" + t + ")",
      ] {
      reject(header + body)
    }
  }
}
