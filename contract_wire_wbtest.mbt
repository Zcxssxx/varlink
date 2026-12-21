///|
fn mirror_service() -> (Interface, Service) raise {
  let schema = parse(
    (
      #|interface example.contract
      #|type Entry (
      #|  name:?string, items:?[](key:int, tag:(red,blue)),
      #|  nested:?[]?[string](red,blue), labels:[string]()
      #|)
      #|method Echo(data:Entry) -> (data:Entry)
    ),
  )
  let svc = sample()
  svc.register(schema)
  svc.bind("example.contract.Echo", c => reply(parameters=c.parameters))
  (schema, svc)
}

///|
test "contract values survive split UTF-8 and coalesced oneway, more and unary calls" {
  let (schema, svc) = mirror_service()
  let target = "example.contract.Echo"
  let values : Array[Json] = [
    { "data": { "labels": {} } },
    {
      "data": {
        "name": null,
        "items": null,
        "nested": null,
        "labels": { "a": {}, "b": {} },
      },
    },
    {
      "data": {
        "name": "🍊\u{0}字",
        "items": [{ "key": 3, "tag": "red" }],
        "nested": [null, {}, { "x": "blue" }, null],
        "labels": { "🍊": {} },
      },
    },
  ]
  let c = Client::checked([schema])
  let s = Server::new(svc)
  let mut batch = b""
  for value in values {
    batch += c.send(call(target, parameters=value, oneway=true))
    batch += c.send(call(target, parameters=value, more=true))
  }
  batch += c.send(call(target, parameters=values[0]))
  for b in batch {
    s.feed(Bytes::from_array([b]))
  }
  let mut output = b""
  while s.next() is Some(data) {
    output += data
  }
  let expected = values + [values[0]]
  for cut in 0..<=output.length() {
    let receiver = Client::checked([schema])
    for v in expected {
      ignore(receiver.send(call(target, parameters=v, more=true)))
    }
    let deliveries = receiver.feed(output[:cut]) + receiver.feed(output[cut:])
    assert_true(deliveries.map(d => d.response.parameters) == expected)
    receiver.finish()
  }
  assert_true(c.feed(output).map(d => d.response.parameters) == expected)
  c.finish()
  s.finish()
}

///|
test "invalid nested inputs are silent for oneway and precise for ordinary calls" {
  let (_, svc) = mirror_service()
  let target = "example.contract.Echo"
  let cases : Array[(Json, String)] = [
    ({ "labels": [] }, "data.labels"),
    ({ "labels": { "k": null } }, "data.labels[k]"),
    ({ "labels": { "k": { "bad": 1 } } }, "data.labels[k].bad"),
    ({ "labels": {}, "name": 1 }, "data.name"),
    ({ "labels": {}, "items": [null] }, "data.items[0]"),
    (
      { "labels": {}, "items": [{ "key": 2, "tag": "green" }] },
      "data.items[0].tag",
    ),
    ({ "labels": {}, "nested": [null, { "key": null }] }, "data.nested[1][key]"),
    ({ "labels": {}, "nested": [{ "key": "green" }] }, "data.nested[0][key]"),
  ]
  let s = Server::new(svc)
  for pair in cases {
    let params : Json = { "data": pair.0 }
    s.feed(call(target, parameters=params, oneway=true).encode())
    assert_eq(s.next(), None)
    let response = answer(s, call(target, parameters=params))
    assert_eq(response.error, Some("org.varlink.service.InvalidParameter"))
    assert_true(response.parameters == { "parameter": Json::string(pair.1) })
  }
  assert_eq(
    answer(s, call(target, parameters={ "data": { "labels": {} } })).error,
    None,
  )
  s.finish()
}

///|
test "six standard faults use their declared parameters and never answer oneway" {
  let cases : Array[(String, String, Json)] = [
    ("other.api.Read", "InterfaceNotFound", { "interface": "other.api" }),
    ("a.b.NoMethod", "MethodNotFound", { "method": "a.b.NoMethod" }),
    ("a.b.Unbound", "MethodNotImplemented", { "method": "a.b.Unbound" }),
    (
      "org.varlink.service.GetInterfaceDescription",
      "InvalidParameter",
      { "parameter": "interface" },
    ),
    ("a.b.Stop", "PermissionDenied", {}),
    ("a.b.Watch", "ExpectedMore", {}),
  ]
  let s = Server::new(sample())
  for item in cases {
    s.feed(call(item.0, oneway=true).encode())
    assert_eq(s.next(), None)
    let r = answer(s, call(item.0))
    assert_eq(r.error, Some("org.varlink.service." + item.1))
    assert_true(!r.continues && r.parameters == item.2)
    let id = "org.varlink.service." + item.1
    let c = Client::checked([])
    ignore(c.send(call("org.varlink.service.GetInfo", more=true)))
    broken(() => {
      ignore(
        c.feed(
          frame({ "error": Json::string(id), "parameters": { "wrong": false } }),
        ),
      )
    })
    assert_true(c.is_closed())
  }
  s.finish()
}

///|
test "introspection returns exact source and rejects extra and wrongly typed inputs" {
  let (schema, svc) = mirror_service()
  let server = Server::new(svc)
  let info = "org.varlink.service.GetInfo"
  let desc = "org.varlink.service.GetInterfaceDescription"
  for
    bad in [
      call(info, parameters={ "extra": 1 }),
      call(desc, parameters={ "interface": null }),
      call(desc, parameters={ "interface": false }),
      call(desc, parameters={ "interface": "example.contract", "extra": true }),
    ] {
    assert_eq(
      answer(server, bad).error,
      Some("org.varlink.service.InvalidParameter"),
    )
  }
  let r = answer(
    server,
    call(desc, parameters={ "interface": "example.contract" }, more=true),
  )
  assert_true(
    r.parameters == { "description": Json::string(schema.source) } &&
    !r.continues,
  )
  let result = answer(server, call(info, parameters=null, more=true))
  assert_true(
    result.parameters ==
    {
      "vendor": "v",
      "product": "p",
      "version": "1",
      "url": "https://example.org",
      "interfaces": ["org.varlink.service", "a.b", "example.contract"],
    },
  )
  server.finish()
}

///|
test "bad UTF-8 including overlong, truncated and surrogate byte sequences closes the connection" {
  for
    bytes in [
      b"\xc0\x80", b"\xc1\xbf", b"\xe0\x80\x80", b"\xed\xa0\x80", b"\xf4\x90\x80\x80",
      b"\xf0\x9f", b"\x80",
    ] {
    let s = Server::new(sample())
    s.feed(
      b"{\"method\":\"a.b.Echo\",\"parameters\":{\"x\":\"" + bytes + b"\"}}\x00",
    )
    broken(() => ignore(s.next()))
    broken(() => s.feed(frame({ "method": "a.b.Stop" })))
  }
}

///|
test "invalid JSON syntax, invalid method names and nonboolean options fail closed" {
  for
    msg in [
      "", "[]", "null", "{}", "{\"method\":null}", "{\"method\":\"a.b.Stop\",}",
      "{\"method\":\"a.b.Stop\",\"method\":\"a.b.Echo\"}", "{\"method\":\"a.b.Stop\",\"more\":1}",
      "{\"method\":\"a.b.Stop\",\"parameters\":{\"x\":01}}", "{\"method\":\".foo.B\"}",
      "{\"method\":\"a.b.bad\"}",
    ] {
    let s = Server::new(sample())
    s.feed(@utf8.encode(msg + "\u{0}"))
    broken(() => ignore(s.next()))
    broken(() => ignore(s.next()))
  }
}
