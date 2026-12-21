///|
fn counter() -> @varlink.Service raise {
  let svc = echo()
  svc.register(
    @varlink.parse(
      (
        #|interface example.counter
        #|method Set(n:int)->()
        #|method Read()->(n:int)
        #|method Watch(stop:bool)->(n:int)
        #|method Blocked()->()
      ),
    ),
  )
  let mut saved : Json = { "n": 0 }
  svc.bind("example.counter.Set", c => {
    saved = c.parameters
    @varlink.reply()
  })
  svc.bind("example.counter.Read", _ => @varlink.reply(parameters=saved))
  svc.bind("example.counter.Blocked", _ => @varlink.denied())
  svc.stream("example.counter.Watch", c => {
    let mut index = 0
    () => {
      index += 1
      if index == 3 && c.parameters == { "stop": true } {
        @varlink.denied()
      } else {
        @varlink.reply(
          parameters={ "n": Json::number(index.to_double()) },
          continues=index < 3,
        )
      }
    }
  })
  svc
}

///|
async test "typed discovery, notify and request reuse the same connection" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let info = peer.get_info(timeout_ms=3000)
    assert_eq([info.vendor, info.product, info.version, info.url], [
      "Test", "Echo", "1", "https://example.org",
    ])
    assert_true(info.interfaces.contains("example.counter"))
    ignore(peer.discover("example.counter", timeout_ms=3000))
    peer.notify("example.counter.Set", parameters={ "n": 7 }, timeout_ms=3000)
    peer.notify("example.counter.Blocked")
    assert_eq(peer.client.pending(), 0)
    let fault = peer.request("example.counter.Blocked")
    assert_eq(fault.error, Some("org.varlink.service.PermissionDenied"))
    assert_true(
      peer.request("example.counter.Read", timeout_ms=3000).parameters ==
      { "n": 7 },
    )
    peer.client.finish()
  })
}

///|
async test "stream distinguishes intermediate, final and error replies including unary fallback" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.counter"))
    for stop in [true, false] {
      let items = []
      let last = peer.stream(
        "example.counter.Watch",
        item => {
          assert_true(item.continues)
          items.push(item.parameters)
        },
        parameters={ "stop": Json::boolean(stop) },
        timeout_ms=3000,
      )
      assert_true(items == [{ "n": 1 }, { "n": 2 }])
      assert_false(last.continues)
      if stop {
        assert_eq(last.error, Some("org.varlink.service.PermissionDenied"))
      } else {
        assert_true(last.parameters == { "n": 3 })
      }
    }
    let r = peer.stream("example.counter.Read", _ => {
      fail("unexpected intermediate reply")
    })
    assert_true(r.parameters == { "n": 0 })
    peer.client.finish()
  })
}

///|
async test "invalid timeout and rejected parameters never queue a call" {
  let svc = echo()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    for ms in [-1, 0] {
      let bad = try {
        ignore(peer.get_info(timeout_ms=ms))
        false
      } catch {
        @transport.InvalidTimeout(n) => n == ms
        e => raise e
      }
      assert_true(bad)
    }
    ignore(peer.discover("example.echo"))
    let bad = try {
      peer.notify("example.echo.Echo", parameters={ "msg": 1 })
      false
    } catch {
      @varlink.ProtocolError(_) => true
      e => raise e
    }
    assert_true(bad && !peer.client.is_closed())
    assert_eq(peer.client.pending(), 0)
    assert_eq(peer.get_info().product, "Echo")
  })
}

///|
async test "exclusive calls refuse to take a pipeline slot or reenter from a callback" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.counter"))
    peer.send(@varlink.call("example.counter.Read"))
    let busy = try {
      ignore(peer.get_info())
      false
    } catch {
      @transport.BusyPeer => true
      e => raise e
    }
    assert_true(busy)
    assert_eq(peer.receive()[0].target, "example.counter.Read")
    let last = peer.stream(
      "example.counter.Watch",
      _ => {
        let locked = try {
          peer.notify("example.counter.Blocked")
          false
        } catch {
          @transport.BusyPeer => true
          e => raise e
        }
        assert_true(locked)
      },
      parameters={ "stop": false },
    )
    assert_true(last.parameters == { "n": 3 })
    assert_eq(peer.get_info().vendor, "Test")
  })
}

///|
async test "timeout aborts incomplete input and prevents late reply reuse" {
  loopback(
    conn => {
      ignore(conn.read_until("\u{0}"))
      conn.write(b"{\"parameters\":")
      ignore(conn.read_some())
    },
    peer => {
      let timeout = try {
        ignore(peer.get_info(timeout_ms=200))
        false
      } catch {
        @async.TimeoutError => true
        e => raise e
      }
      assert_true(timeout && peer.client.is_closed())
      assert_eq(peer.client.pending(), 0)
      let closed = try {
        ignore(peer.get_info())
        false
      } catch {
        @varlink.ProtocolError(_) => true
        e => raise e
      }
      assert_true(closed)
    },
  )
}

///|
async fn send_batch(conn : @socket.Tcp) -> Unit {
  ignore(conn.read_until("\u{0}"))
  let next = @varlink.reply(parameters={ "n": 1 }, continues=true).encode()
  let last = @varlink.reply(parameters={ "n": 2 }).encode()
  conn.write(next + last)
}

///|
async test "one budget includes async stream callback time" {
  loopback(send_batch, peer => {
    peer.client.register(
      @varlink.parse(
        "interface example.counter\nmethod Watch(stop:bool)->(n:int)",
      ),
    )
    let mut entered = false
    let timed = try {
      ignore(
        peer.stream(
          "example.counter.Watch",
          _ => {
            entered = true
            @async.sleep(2000)
          },
          parameters={ "stop": false },
          timeout_ms=200,
        ),
      )
      false
    } catch {
      @async.TimeoutError => true
      e => raise e
    }
    assert_true(entered && timed && peer.client.is_closed())
  })
}

///|
priv suberror StopDelivery

///|
async test "callback exceptions stop delivery and abort the connection" {
  loopback(send_batch, peer => {
    peer.client.register(
      @varlink.parse(
        "interface example.counter\nmethod Watch(stop:bool)->(n:int)",
      ),
    )
    let mut seen = 0
    let failed = try {
      ignore(
        peer.stream(
          "example.counter.Watch",
          _ => {
            seen += 1
            raise StopDelivery
          },
          parameters={ "stop": false },
        ),
      )
      false
    } catch {
      StopDelivery => true
      e => raise e
    }
    assert_true(failed && peer.client.is_closed())
    assert_eq(seen, 1)
  })
}

///|
async test "a blocked oneway write is covered by the same timeout" {
  let (reader, writer) = @io.pipe()
  defer reader.close()
  defer writer.close()
  let peer = @transport.Peer::new(reader, writer)
  let timed = try {
    peer.notify("example.counter.Set", parameters={ "n": 8 }, timeout_ms=100)
    false
  } catch {
    @async.TimeoutError => true
    e => raise e
  }
  assert_true(timed && peer.client.is_closed())
  assert_eq(peer.client.pending(), 0)
}

///|
async test "typed metadata preserves remote errors without closing the peer" {
  let svc = echo()
  svc.bind("org.varlink.service.GetInfo", _ => @varlink.denied())
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let denied = try {
      ignore(peer.get_info())
      false
    } catch {
      @transport.RemoteFailure(name, data) =>
        name == "org.varlink.service.PermissionDenied" &&
        data == Json::empty_object()
      e => raise e
    }
    assert_true(denied)
    assert_eq(
      peer.discover("example.echo", timeout_ms=3000).name,
      "example.echo",
    )
    assert_eq(peer.client.pending(), 0)
  })
}
