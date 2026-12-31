///|
test "a single reply binding must never be invoked twice for one call" {
  let svc = sample()
  let mut calls = 0
  svc.bind("a.b.Stop", _ => {
    calls += 1
    reply(continues=true)
  })
  let s = Server::new(svc)
  let c = Client::new()
  s.feed(
    c.send(call("a.b.Stop", more=true)) +
    c.send(call("a.b.Echo", parameters={ "x": "next" })),
  )
  let first = c.feed(s.next().unwrap())[0]
  let second = c.feed(s.next().unwrap())[0]
  assert_eq(calls, 1)
  assert_eq(first.response.error, Some("org.varlink.service.InvalidParameter"))
  assert_false(first.response.continues)
  assert_eq(second.target, "a.b.Echo")
  assert_true(second.response.parameters == { "x": "next" })
  c.finish()
  s.finish()
}

///|
test "an unsolicited reply prefix cannot be attributed to a future call" {
  for head in [b"", b"{}\x00"] {
    let c = Client::new()
    if !head.is_empty() {
      ignore(c.send(call("a.b.Stop")))
    }
    let delivered = []
    let reason = try {
      delivered.append(c.feed(head + b"{"))
      c.check_error()
      ""
    } catch {
      ProtocolError(s) => s
    }
    assert_eq(reason, "unsolicited reply")
    assert_eq(delivered.length(), if head.is_empty() { 0 } else { 1 })
    assert_true(c.is_closed())
    broken(() => ignore(c.send(call("a.b.Echo"))))
  }
}

///|
test "strict standalone call decoding mirrors outbound shape and flag checks" {
  for
    invalid in (
      [
        { "method": "a.b.F", "parameters": [] },
        { "method": "a.b.F", "parameters": "x" },
        { "method": "a.b.F", "more": true, "oneway": true },
        { "method": "a.b.F", "more": true, "upgrade": true },
        { "method": "a.b.F", "oneway": true, "upgrade": true },
      ] : Array[Json]) {
    broken(() => ignore(Call::decode(invalid)))
  }
}

///|
test "malformed optional fields on addressed oneway calls leave the next request intact" {
  let s = Server::new(sample())
  let c = Client::new()
  s.feed(
    frame({ "method": "a.b.Stop", "oneway": true, "more": 0 }) +
    frame({ "method": "a.b.Stop", "oneway": true, "upgrade": "yes" }) +
    frame({ "method": "a.b.Stop", "oneway": true, "bad": true }) +
    c.send(call("a.b.Echo", parameters={ "x": "ok" })),
  )
  let d = c.feed(s.next().unwrap())
  assert_eq(d.length(), 1)
  assert_true(d[0].response.parameters == { "x": "ok" })
  assert_eq(s.next(), None)
  c.finish()
  s.finish()
}
