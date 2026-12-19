///|
fn sample() -> Service raise {
  let s = Service::new(
    vendor="v",
    product="p",
    version="1",
    url="https://example.org",
  )
  s.register(
    parse(
      "interface a.b\nmethod Echo(x:?string)->(x:?string)\nmethod Stop()->()\nmethod Unbound()->()\nmethod Watch()->(n:int)\nmethod Bad()->(v:int)\nerror Lost(id:int)",
    ),
  )
  s.bind("a.b.Echo", c => reply(parameters=c.parameters), upgrade=true)
  s.bind("a.b.Bad", _ => reply(parameters={ "v": false }))
  s.bind("a.b.Stop", _ => denied())
  s.stream("a.b.Watch", _ => {
    let mut n = 0
    () => {
      n += 1
      reply(parameters={ "n": Json::number(n.to_double()) }, continues=n < 3)
    }
  })
  s
}

///|
fn answer(s : Server, c : Call) -> Reply raise {
  s.feed(c.encode())
  let data = s.next().unwrap()
  Reply::decode(Framer::new().feed(data)[0])
}

///|
test "service discovery returns installed contracts and metadata" {
  let s = Server::new(sample())
  let info = answer(s, call("org.varlink.service.GetInfo"))
  assert_true(
    info.parameters ==
    {
      "vendor": "v",
      "product": "p",
      "version": "1",
      "url": "https://example.org",
      "interfaces": ["org.varlink.service", "a.b"],
    },
  )
  for name in ["org.varlink.service", "a.b"] {
    let desc = answer(
      s,
      call("org.varlink.service.GetInterfaceDescription", parameters={
        "interface": Json::string(name),
      }),
    )
    guard desc.parameters is Object(m) &&
      m.get("description") is Some(String(text)) else {
      fail("no IDL")
    }
    assert_eq(parse(text).name, name)
  }
}

///|
test "six standard errors, invalid input/output, invalid custom error" {
  let svc = sample()
  let s = Server::new(svc)
  for
    pair in [
      (call("x.y.Echo"), "InterfaceNotFound"),
      (
        call("org.varlink.service.GetInterfaceDescription", parameters={
          "interface": "x.y",
        }),
        "InterfaceNotFound",
      ),
      (call("a.b.Missing"), "MethodNotFound"),
      (call("a.b.Unbound"), "MethodNotImplemented"),
      (call("a.b.Stop"), "PermissionDenied"),
      (call("a.b.Watch"), "ExpectedMore"),
      (call("a.b.Echo", parameters={ "x": true }), "InvalidParameter"),
      (call("a.b.Bad"), "InvalidParameter"),
      (call("org.varlink.service.GetInterfaceDescription"), "InvalidParameter"),
    ] {
    assert_eq(answer(s, pair.0).error, Some("org.varlink.service." + pair.1))
  }
  svc.bind("a.b.Stop", _ => reply(error="a.b.Lost", parameters={ "id": "x" }))
  assert_true(answer(s, call("a.b.Stop")).parameters == { "parameter": "id" })
  svc.bind("a.b.Stop", _ => reply(error="a.b.Fake"))
  assert_eq(
    answer(s, call("a.b.Stop")).error,
    Some("org.varlink.service.InvalidParameter"),
  )
  s.feed(frame({ "method": "a.b.Echo", "parameters": [] }))
  assert_eq(
    Reply::decode(Framer::new().feed(s.next().unwrap())[0]).error,
    Some("org.varlink.service.InvalidParameter"),
  )
}

///|
test "oneway executes but never replies even on failure, followed by pipelined echo" {
  let svc = sample()
  let mut count = 0
  svc.bind("a.b.Stop", _ => {
    count += 1
    denied()
  })
  let s = Server::new(svc)
  let client = Client::new()
  for
    c in [
      call("a.b.Stop", oneway=true),
      call("a.b.Echo", oneway=true),
      call("x.y.Foo", oneway=true),
      call("a.b.Missing", oneway=true),
      call("a.b.Echo", parameters={ "x": 2 }, oneway=true),
    ] {
    s.feed(client.send(c))
    assert_eq(s.next(), None)
  }
  assert_eq(count, 1)
  assert_eq(client.pending(), 0)
  s.feed(
    client.send(call("a.b.Stop", oneway=true)) +
    client.send(call("a.b.Echo", parameters={ "x": null })),
  )
  let result = client.feed(s.next().unwrap())
  assert_true(result[0].response.parameters == { "x": null })
  assert_eq(count, 2)
  assert_eq(s.next(), None)
  client.finish()
  s.finish()
}

///|
test "lazy flow control holds back dispatch until terminal reply" {
  let svc = sample()
  let mut touched = false
  svc.bind("a.b.Stop", _ => {
    touched = true
    reply()
  })
  let s = Server::new(svc)
  let c = Client::new()
  s.feed(
    c.send(call("a.b.Watch", more=true)) + c.send(call("a.b.Stop", more=true)),
  )
  for n in 1..<=3 {
    let d = c.feed(s.next().unwrap())[0]
    assert_eq(d.target, "a.b.Watch")
    assert_true(d.response.parameters == { "n": Json::number(n.to_double()) })
    assert_eq(d.response.continues, n < 3)
    assert_eq(c.pending(), if n < 3 { 2 } else { 1 })
    assert_false(touched)
  }
  assert_eq(c.feed(s.next().unwrap())[0].target, "a.b.Stop")
  assert_true(touched)
  c.finish()
}

///|
test "explicit false or error releases the oldest call" {
  for
    terminal in [
      frame({ "continues": false }),
      reply(error="a.b.Lost", parameters={ "id": 1 }).encode(),
    ] {
    let c = Client::new()
    ignore(c.send(call("a.b.Watch", more=true)))
    ignore(c.send(call("a.b.Echo")))
    let data = frame({ "continues": true }) + terminal + frame({})
    assert_eq(c.feed(data).map(d => d.target), [
      "a.b.Watch", "a.b.Watch", "a.b.Echo",
    ])
    c.finish()
  }
}

///|
test "protocol failures close connections and unfinished calls fail at EOF" {
  for b in [frame({}), b"trash\x00", b"\xff\x00", frame({ "method": "short" })] {
    let s = Server::new(sample())
    s.feed(b)
    broken(() => ignore(s.next()))
    broken(() => s.feed(frame({ "method": "a.b.Stop" })))
  }
  let c = Client::new()
  ignore(c.send(call("a.b.Stop")))
  broken(() => ignore(c.feed(frame({ "continues": true }))))
  broken(() => ignore(c.send(call("a.b.Stop"))))
  broken(() => ignore(Client::new().feed(frame({}))))
  let d = Client::new()
  ignore(d.send(call("a.b.Watch", more=true)))
  ignore(d.feed(frame({ "continues": true })))
  broken(() => d.finish())
}

///|
test "upgrade transfers opaque bytes and a refusal restores normal operation" {
  let s = Server::new(sample())
  let c = Client::new()
  s.feed(c.send(call("a.b.Stop", upgrade=true)))
  assert_true(c.feed(s.next().unwrap())[0].response.error is Some(_))
  s.feed(c.send(call("a.b.Echo", upgrade=true)) + b"\xff\x00")
  broken(() => ignore(c.send(call("a.b.Stop"))))
  ignore(c.feed(s.next().unwrap() + b"\x00\x01"))
  assert_true(c.upgraded && s.upgraded)
  assert_eq(c.tail, b"\x00\x01")
  assert_eq(s.take_tail(), [b"\xff\x00"])
  broken(() => ignore(c.send(call("a.b.Echo"))))
}
