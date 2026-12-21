///|
async test "discovery deduplicates lookups, keeps input order and trusts cached definitions" {
  let svc = echo()
  let requests = []
  svc.bind("org.varlink.service.GetInterfaceDescription", c => {
    guard c.parameters is Object(p) && p.get("interface") is Some(String(name)) else {
      return @varlink.denied()
    }
    requests.push(name)
    @varlink.reply(parameters={
      "description": Json::string("interface " + name),
    })
  })
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let names = ["demo.beta", "org.varlink.service", "demo.beta", "demo.alpha"]
    let schemas = peer.discover_many(names, timeout_ms=3000)
    assert_eq(schemas.map(s => s.name), names)
    assert_eq(schemas[1].source, @varlink.service_idl)
    assert_eq(requests, ["demo.beta", "demo.alpha"])
    peer.send(@varlink.call("org.varlink.service.GetInfo"))
    assert_eq(peer.discover_many(names).map(s => s.name), names)
    assert_eq(peer.discover_many([]).length(), 0)
    assert_eq(peer.client.pending(), 1)
    ignore(peer.receive())
    assert_eq(requests.length(), 2)
  })
}

///|
async test "invalid names and invalid timeout cause no lookups" {
  let svc = echo()
  let mut count = 0
  svc.bind("org.varlink.service.GetInterfaceDescription", _ => {
    count += 1
    @varlink.denied()
  })
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let bad = try {
      ignore(peer.discover_many(["example.echo", "invalid"]))
      false
    } catch {
      @transport.InvalidInterfaceName(name) => name == "invalid"
      e => raise e
    }
    assert_true(bad)
    let invalid = try {
      ignore(peer.discover_many(["example.echo"], timeout_ms=0))
      false
    } catch {
      @transport.InvalidTimeout(0) => true
      e => raise e
    }
    assert_true(invalid)
    assert_eq(peer.get_info().vendor, "Test")
    assert_eq(count, 0)
  })
}

///|
async test "middle lookup fault drains later replies and leaves all misses uncached" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let failed = try {
      ignore(
        peer.discover_many(["example.counter", "not.here", "example.echo"]),
      )
      false
    } catch {
      @transport.RemoteFailure(name, p) =>
        name == "org.varlink.service.InterfaceNotFound" &&
        p == { "interface": "not.here" }
      e => raise e
    }
    assert_true(failed)
    assert_true(peer.client.contract("example.counter") is None)
    assert_true(peer.client.contract("example.echo") is None)
    assert_eq(peer.client.pending(), 0)
    let names = peer.get_info().interfaces
    assert_eq(peer.discover_many(names).map(s => s.name), names)
    assert_true(peer.request("example.counter.Read").parameters == { "n": 0 })
  })
}

///|
async test "wrong or malformed contract cannot partially install the previous description" {
  for text in ["interface bad.other", "interface demo.beta\ntype Bad int"] {
    let svc = echo()
    svc.bind("org.varlink.service.GetInterfaceDescription", c => {
      let source = if c.parameters == { "interface": "demo.alpha" } {
        "interface demo.alpha"
      } else {
        text
      }
      @varlink.reply(parameters={ "description": Json::string(source) })
    })
    loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
      let failed = try {
        ignore(peer.discover_many(["demo.alpha", "demo.beta"]))
        false
      } catch {
        @transport.UnexpectedInterface(want, got) =>
          want == "demo.beta" &&
          got == "bad.other" &&
          text == "interface bad.other"
        @varlink.InvalidDefinition(_, _) => text.contains("type Bad")
        e => raise e
      }
      assert_true(failed)
      for name in ["demo.alpha", "demo.beta", "bad.other"] {
        assert_true(peer.client.contract(name) is None)
      }
      assert_eq(peer.get_info().product, "Echo")
    })
  }
}

///|
async test "a missing description times out without installing earlier successes" {
  loopback(
    conn => {
      for _ in 0..<2 {
        ignore(conn.read_until("\u{0}"))
      }
      conn.write(
        @varlink.reply(parameters={ "description": "interface demo.alpha" }).encode(),
      )
      ignore(conn.read_some())
    },
    peer => {
      let timed = try {
        ignore(peer.discover_many(["demo.alpha", "demo.beta"], timeout_ms=250))
        false
      } catch {
        @async.TimeoutError => true
        e => raise e
      }
      assert_true(timed && peer.client.is_closed())
      assert_eq(peer.client.pending(), 0)
      assert_true(peer.client.contract("demo.alpha") is None)
    },
  )
}
