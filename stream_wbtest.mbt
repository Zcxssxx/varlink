///|
test "declared error interrupts a stream before the next call" {
  let svc = sample()
  svc.stream("a.b.Watch", _ => {
    let mut first = true
    () => {
      if first {
        first = false
        reply(parameters={ "n": 1 }, continues=true)
      } else {
        reply(error="a.b.Lost", parameters={ "id": 7 })
      }
    }
  })
  let client = Client::new()
  let server = Server::new(svc)
  let batch = client.send(call("a.b.Watch", more=true)) +
    client.send(call("a.b.Echo"))
  for i in 0..<batch.length() {
    server.feed(batch[i:i + 1].to_owned())
  }
  let bytes = server.next().unwrap() +
    server.next().unwrap() +
    server.next().unwrap()
  let out = client.feed(bytes)
  assert_true(out[0].response.continues)
  assert_eq(out[1].response.error, Some("a.b.Lost"))
  assert_true(out[1].response.parameters == { "id": 7 })
  assert_eq(out[2].target, "a.b.Echo")
  client.finish()
  server.finish()
}

///|
test "invalid nested output terminates a stream with InvalidParameter" {
  let svc = sample()
  svc.register(
    parse("interface a.c\nmethod List()->(items:?[]?[string](red,green))"),
  )
  svc.stream("a.c.List", _ => {
    let mut sent = false
    () => {
      if sent {
        reply(parameters={ "items": [null, { "a": "blue" }] }, continues=true)
      } else {
        sent = true
        reply(parameters={ "items": [null, { "a": "red" }] }, continues=true)
      }
    }
  })
  let s = Server::new(svc)
  let c = Client::new()
  s.feed(c.send(call("a.c.List", more=true)) + c.send(call("a.b.Echo")))
  assert_true(c.feed(s.next().unwrap())[0].response.continues)
  let fault = c.feed(s.next().unwrap())[0].response
  assert_eq(fault.error, Some("org.varlink.service.InvalidParameter"))
  assert_true(fault.parameters == { "parameter": "items[1][a]" })
  assert_eq(c.feed(s.next().unwrap())[0].target, "a.b.Echo")
  c.finish()
}

///|
test "empty and null envelope alternatives, invalid oneway body, and coalesced calls" {
  let server = Server::new(sample())
  server.feed(
    frame({ "method": "a.b.Echo", "parameters": [], "oneway": true }) +
    frame({ "method": "a.b.Echo", "parameters": null }) +
    frame({ "method": "a.b.Echo", "parameters": { "x": null } }) +
    frame({ "method": "a.b.Echo", "parameters": { "x": "ok" } }),
  )
  let codec = Framer::new()
  for want in ([{}, { "x": null }, { "x": "ok" }] : Array[Json]) {
    let r = Reply::decode(codec.feed(server.next().unwrap())[0])
    assert_true(r.error == None && r.parameters == want)
  }
  assert_eq(server.next(), None)
  server.finish()
}
