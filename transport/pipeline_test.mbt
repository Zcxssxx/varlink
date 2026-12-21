///|
fn read_counter() -> @varlink.Call {
  @varlink.call("example.counter.Read")
}

///|
fn set_counter(n : Int32) -> @varlink.Call {
  @varlink.call("example.counter.Set", oneway=true, parameters={
    "n": Json::number(n.to_double()),
  })
}

///|
async test "pipeline orders duplicate targets, silent faults, streams and fallback" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.counter"))
    let calls = [
      set_counter(7),
      read_counter(),
      @varlink.call("example.counter.Watch", more=true, parameters={
        "stop": true,
      }),
      @varlink.call("example.counter.Blocked", oneway=true),
      set_counter(9),
      @varlink.call("example.counter.Read", more=true),
      read_counter(),
    ]
    let indices = []
    let replies = []
    peer.pipeline(
      calls,
      (i, d) => {
        calls.clear()
        indices.push(i)
        replies.push(d.response)
        @async.sleep(1)
      },
      timeout_ms=3000,
    )
    assert_eq(indices, [1, 2, 2, 2, 5, 6])
    assert_true(replies[0].parameters == { "n": 7 })
    assert_true(replies[1].continues && replies[2].continues)
    assert_eq(replies[3].error, Some("org.varlink.service.PermissionDenied"))
    assert_true(!replies[4].continues && replies[4].parameters == { "n": 9 })
    assert_true(replies[5].parameters == { "n": 9 })
    assert_eq(peer.client.pending(), 0)
    assert_eq(peer.get_info().product, "Echo")
  })
}

///|
async test "empty and oneway-only batches never read and await the last write" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.counter"))
    peer.pipeline([], (_, _) => fail("empty"))
    peer.pipeline(
      [set_counter(3), set_counter(8)],
      (_, _) => fail("unexpected"),
      timeout_ms=3000,
    )
    assert_true(peer.request("example.counter.Read").parameters == { "n": 8 })
  })
}

///|
async test "local rejection writes nothing and preserves manual pending calls" {
  let svc = counter()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.counter"))
    let bad = @varlink.call("example.counter.Set", parameters={ "n": "bad" })
    let rejected = try {
      peer.pipeline([set_counter(7), bad], (_, _) => fail("invalid"))
      false
    } catch {
      @varlink.ProtocolError(_) => true
      e => raise e
    }
    assert_true(rejected)
    peer.send(read_counter())
    let busy = try {
      peer.pipeline([set_counter(2)], (_, _) => fail("busy"))
      false
    } catch {
      @transport.BusyPeer => true
      e => raise e
    }
    assert_true(busy)
    assert_true(peer.receive()[0].response.parameters == { "n": 0 })
  })
}

///|
async test "unbuffered duplex pipes require simultaneous progress in both directions" {
  let (requests, tx) = @io.pipe()
  let (rx, replies) = @io.pipe()
  defer requests.close()
  defer rx.close()
  let svc = counter()
  @async.with_timeout(4000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        defer replies.close()
        ignore(@transport.serve(svc, requests, replies))
      })
      defer tx.close()
      let peer = @transport.Peer::checked(rx, tx)
      ignore(peer.discover("example.counter"))
      let seen = []
      peer.pipeline([read_counter(), set_counter(5), read_counter()], (i, d) => {
        seen.push(i)
        assert_true(
          d.response.parameters ==
          (if i == 0 { { "n": 0 } } else { { "n": 5 } }),
        )
        let busy = try {
          ignore(peer.get_info())
          false
        } catch {
          @transport.BusyPeer => true
          e => raise e
        }
        assert_true(busy)
      })
      assert_eq(seen, [0, 2])
    })
  })
}

///|
async test "an expired batch cancels a blocked second write even without reply slots" {
  let (rx, tx) = @io.pipe()
  defer rx.close()
  defer tx.close()
  let peer = @transport.Peer::new(rx, tx)
  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(rx.read_some()))
    let timed = try {
      peer.pipeline(
        [set_counter(1), set_counter(2)],
        (_, _) => fail("unexpected"),
        timeout_ms=200,
      )
      false
    } catch {
      @async.TimeoutError => true
      e => raise e
    }
    assert_true(timed && peer.client.is_closed())
    assert_eq(peer.client.pending(), 0)
  })
}

///|
async test "callback failure on a coalesced reply stops delivery and closes the peer" {
  loopback(
    conn => {
      for _ in 0..<2 {
        ignore(conn.read_until("\u{0}"))
      }
      conn.write(@varlink.denied().encode() + @varlink.denied().encode())
    },
    peer => {
      let info = @varlink.call("org.varlink.service.GetInfo")
      let seen = []
      let failed = try {
        peer.pipeline([info, info], (i, _) => {
          seen.push(i)
          raise StopDelivery
        })
        false
      } catch {
        StopDelivery => true
        e => raise e
      }
      assert_true(failed && peer.client.is_closed())
      assert_eq(seen, [0])
      assert_eq(peer.client.pending(), 0)
    },
  )
}

///|
async test "final upgrade transfers binary bytes without treating them as a third reply" {
  let (requests, tx) = @io.pipe()
  let (rx, replies) = @io.pipe()
  defer requests.close()
  defer tx.close()
  defer rx.close()
  defer replies.close()
  let peer = @transport.Peer::new(rx, tx)
  @async.with_timeout(3000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        for _ in 0..<2 {
          ignore(requests.read_until("\u{0}"))
        }
        replies.write(b"{}\x00{}\x00\xff\x00\x01")
      })
      let indices = []
      peer.pipeline(
        [read_counter(), @varlink.call("example.counter.Open", upgrade=true)],
        (i, _) => indices.push(i),
      )
      assert_eq(indices, [0, 1])
      assert_true(peer.client.upgraded)
      assert_eq(peer.client.tail, b"\xff\x00\x01")
      assert_eq(peer.client.pending(), 0)
    })
  })
}

///|
async test "writer failure cancels a reader blocked on a previous reply" {
  let (requests, tx) = @io.pipe()
  let (rx, replies) = @io.pipe()
  defer tx.close()
  defer rx.close()
  defer replies.close()
  let peer = @transport.Peer::new(rx, tx)
  @async.with_timeout(3000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        defer requests.close()
        ignore(requests.read_some())
      })
      let failed = try {
        peer.pipeline([read_counter(), read_counter()], (_, _) => ())
        false
      } catch {
        @io.PipeClosed => true
        e => raise e
      }
      assert_true(failed && peer.client.is_closed())
      assert_eq(peer.client.pending(), 0)
    })
  })
}

///|
async test "missing terminal reply aborts the batch after earlier replies" {
  loopback(
    conn => {
      for _ in 0..<2 {
        ignore(conn.read_until("\u{0}"))
      }
      conn.write(@varlink.denied().encode())
    },
    peer => {
      let info = @varlink.call("org.varlink.service.GetInfo")
      let seen = []
      let failed = try {
        peer.pipeline([info, info], (i, _) => seen.push(i))
        false
      } catch {
        @varlink.ProtocolError(reason) => reason == "missing final reply"
        e => raise e
      }
      assert_true(failed && peer.client.is_closed())
      assert_eq(seen, [0])
      assert_eq(peer.client.pending(), 0)
    },
  )
}
