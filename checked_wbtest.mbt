///|
fn catalog_client() -> Client raise {
  let schema = parse(
    (
      #|interface org.example.catalog
      #|type Entry (name: string, tags: [string](), note: ?string)
      #|method Lookup(name: string) -> (items: []Entry)
      #|method Ping() -> ()
      #|error Missing(name: string)
    ),
  )
  Client::checked([schema])
}

///|
test "checked requests fail before queue mutation, even for oneway" {
  let c = catalog_client()
  let ping = call("org.example.catalog.Ping")
  ignore(c.send(ping))
  for
    bad in [
      call("unknown.api.Ping"),
      call("org.example.catalog.Unknown"),
      call("org.example.catalog.Missing"),
      call("org.example.catalog.Lookup", oneway=true),
      call("org.example.catalog.Lookup", parameters={ "name": 1 }),
      call("org.example.catalog.Ping", parameters={ "extra": true }),
    ] {
    broken(() => ignore(c.send(bad)))
    assert_eq(c.pending(), 1)
  }
  ignore(c.send(call("org.example.catalog.Ping", oneway=true)))
  let bytes = c.send(ping)
  assert_eq(bytes, ping.encode())
  assert_eq(c.feed(frame({}) + frame({})).length(), 2)
  c.finish()
}

///|
test "every continuation is checked against its own output contract" {
  let c = catalog_client()
  let name = "org.example.catalog.Lookup"
  ignore(c.send(call(name, parameters={ "name": "x" }, more=true)))
  ignore(c.send(call("org.example.catalog.Ping")))
  let first = frame({
    "parameters": {
      "items": [{ "name": "x", "tags": { "a": {} }, "note": null }],
    },
    "continues": true,
  })
  assert_eq(c.feed(first)[0].target, name)
  assert_eq(c.pending(), 2)
  let invalid = frame({
    "parameters": { "items": [{ "name": "x", "tags": { "a": true } }] },
    "continues": true,
  })
  let message = try {
    ignore(c.feed(invalid))
    ""
  } catch {
    ProtocolError(s) => s
  }
  assert_eq(
    message, "org.example.catalog.Lookup invalid reply at items[0].tags[a]",
  )
  broken(() => ignore(c.feed(frame({}))))
}

///|
test "checked clients accept both declared and standard errors as final replies" {
  let c = catalog_client()
  for _ in 0..<3 {
    ignore(
      c.send(
        call(
          "org.example.catalog.Lookup",
          parameters={ "name": "x" },
          more=true,
        ),
      ),
    )
  }
  let first = frame({
    "error": "org.example.catalog.Missing",
    "parameters": { "name": "x" },
  })
  let second = frame({
    "error": "org.varlink.service.InvalidParameter",
    "parameters": { "parameter": "name" },
  })
  let third = frame({ "error": "org.varlink.service.PermissionDenied" })
  let out = c.feed(first + second + third)
  assert_eq(out.length(), 3)
  assert_eq(out[2].response.error, Some("org.varlink.service.PermissionDenied"))
  c.finish()
}

///|
test "the error namespace and payload must match the pending method" {
  for
    invalid in (
      [
        {
          "error": "org.example.catalog.Missing",
          "parameters": { "name": true },
        },
        { "error": "org.example.catalog.Unknown" },
        { "error": "org.example.catalog.Ping" },
        { "error": "org.varlink.service.InvalidParameter" },
        { "error": "org.other.api.Missing", "parameters": { "name": "x" } },
      ] : Array[Json]) {
    let c = catalog_client()
    c.register(parse("interface org.other.api\nerror Missing(name:string)"))
    ignore(c.send(call("org.example.catalog.Ping")))
    broken(() => ignore(c.feed(frame(invalid))))
  }
}

///|
test "discovery contract is built in and existing contracts cannot be replaced" {
  let c = Client::checked([])
  let s = Server::new(sample())
  s.feed(
    c.send(
      call("org.varlink.service.GetInterfaceDescription", parameters={
        "interface": "a.b",
      }),
    ),
  )
  let d = c.feed(s.next().unwrap())[0]
  guard d.response.parameters is Object(p) &&
    p.get("description") is Some(String(source)) else {
    fail("missing contract")
  }
  let schema = parse(source)
  c.register(schema)
  s.feed(c.send(call("a.b.Echo", parameters={ "x": "hello" })))
  let duplicate = try {
    c.register(schema)
    false
  } catch {
    _ => true
  }
  assert_true(duplicate)
  assert_true(
    c.feed(s.next().unwrap())[0].response.parameters == { "x": "hello" },
  )
  c.finish()
  s.finish()
}

///|
test "invalid upgrade confirmation must never hand off the stream" {
  let c = catalog_client()
  ignore(c.send(call("org.example.catalog.Ping", upgrade=true)))
  broken(() => {
    ignore(c.feed(frame({ "parameters": { "unexpected": true } }) + b"\xff"))
  })
  assert_false(c.upgraded)
  assert_eq(c.tail, b"")
}
