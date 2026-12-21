///|
test "register_many rejects every conflict before adding any new contract" {
  let a = parse("interface demo.alpha")
  let b = parse("interface demo.beta")
  let client = batch_client()
  for schemas in [[a, b, a], [a, parse(service_idl)]] {
    let rejected = try {
      client.register_many(schemas)
      false
    } catch {
      InvalidDefinition(_, _) => true
    }
    assert_true(rejected)
    assert_true(
      client.contract(a.name) is None && client.contract(b.name) is None,
    )
  }
  client.register_many([a, b])
  assert_true(
    client.contract(a.name) is Some(_) && client.contract(b.name) is Some(_),
  )
  let unchecked = try {
    Client::new().register_many([a])
    false
  } catch {
    InvalidDefinition(_, _) => true
  }
  assert_true(unchecked)
}

///|
fn batch_client() -> Client raise {
  Client::checked([
    parse("interface demo.batch\nmethod Read()->(v:int)\nmethod Set(v:int)->()"),
  ])
}

///|
test "batch preflight never changes earlier reply slots or locks" {
  let client = batch_client()
  let read = call("demo.batch.Read")
  ignore(client.send(read))
  for
    bad in [
      call("demo.batch.Set", parameters={ "v": false }, oneway=true),
      call("demo.batch.Unknown"),
      call("demo.batch.Read", more=true, oneway=true),
      call(
        "demo.batch.Read",
        extensions=Map([("invalid", Json::empty_object())]),
      ),
      call("demo.batch.Read", upgrade=true, more=true),
    ] {
    let failed = try {
      ignore(client.send_batch([read, bad]))
      false
    } catch {
      ProtocolError(_) => true
    }
    assert_true(failed && !client.is_closed())
    assert_eq(client.pending(), 1)
  }
  assert_eq(client.send_batch([]).length(), 0)
  ignore(client.send_batch([read]))
  let results = client.feed(
    reply(parameters={ "v": 1 }).encode() +
    reply(parameters={ "v": 2 }).encode(),
  )
  assert_eq(results.length(), 2)
  assert_true(results[0].response.parameters == { "v": 1 })
  assert_true(results[1].response.parameters == { "v": 2 })
  client.finish()
}

///|
test "mixed batch retains each wire frame and stream boundaries at every split" {
  let calls = [
    call("demo.batch.Set", parameters={ "v": 4 }, oneway=true),
    call("demo.batch.Read", more=true),
    call("demo.batch.Read"),
  ]
  let data = reply(parameters={ "v": 1 }, continues=true).encode() +
    denied().encode() +
    reply(parameters={ "v": 4 }).encode()
  for split in 0..<(data.length() + 1) {
    let client = batch_client()
    let packets = client.send_batch(calls)
    assert_eq(packets.length(), 3)
    for i, c in calls {
      assert_eq(packets[i], c.encode())
    }
    assert_eq(client.pending(), 2)
    let got = client.feed(data[:split])
    got.append(client.feed(data[split:]))
    assert_eq(got.length(), 3)
    assert_true(got[0].response.continues)
    assert_eq(
      got[1].response.error,
      Some("org.varlink.service.PermissionDenied"),
    )
    assert_true(got[2].response.parameters == { "v": 4 })
    client.finish()
  }
}

///|
test "only a final upgrade is legal and binary tail belongs to the new protocol" {
  let client = Client::new()
  let read = call("demo.batch.Read")
  let upgrade = call("demo.batch.Start", upgrade=true)
  let invalid = try {
    ignore(client.send_batch([upgrade, read]))
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(invalid && client.pending() == 0)
  ignore(client.send_batch([read, upgrade]))
  let locked = try {
    ignore(client.send_batch([read]))
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(locked && client.pending() == 2)
  ignore(client.feed(b"{}\x00{}\x00\x00\xff"))
  assert_true(client.upgraded)
  assert_eq(client.tail, b"\x00\xff")
  let handed_off = try {
    ignore(client.send_batch([read]))
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(handed_off)
}

///|
test "upgrade refusal permits the next batch, EOF forbids it" {
  let client = Client::new()
  ignore(client.send_batch([call("demo.batch.Start", upgrade=true)]))
  ignore(client.feed(denied().encode()))
  assert_true(!client.upgraded)
  let frames = client.send_batch([call("demo.batch.Read", oneway=true)])
  assert_eq(frames.length(), 1)
  assert_eq(client.pending(), 0)
  client.finish()
  let closed = try {
    ignore(client.send_batch([]))
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(closed)
}

///|
test "late invalid output discards the remaining batch" {
  let client = batch_client()
  let read = call("demo.batch.Read")
  ignore(client.send_batch([read, read, read]))
  ignore(client.feed(reply(parameters={ "v": 1 }).encode()))
  let rejected = try {
    ignore(client.feed(reply(parameters={ "v": "wrong" }).encode()))
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(rejected && client.is_closed())
  assert_eq(client.pending(), 0)
}
