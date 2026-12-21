///|
async fn loopback(
  server : async (@socket.Tcp) -> Unit,
  client : async (@transport.Peer) -> Unit,
) -> Unit {
  @async.with_timeout(8000, () => {
    @async.with_task_group(group => {
      let listener = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
      defer listener.close()
      group.spawn_bg(() => {
        let (stream, _) = listener.accept()
        defer stream.close()
        server(stream)
      })
      let conn = @socket.Tcp::connect(listener.addr)
      defer conn.close()
      client(@transport.Peer::checked(conn, conn))
    })
  })
}

///|
fn echo() -> @varlink.Service raise {
  let svc = @varlink.Service::new(
    vendor="Test",
    product="Echo",
    version="1",
    url="https://example.org",
  )
  svc.register(
    @varlink.parse(
      "interface example.echo\nmethod Echo(msg:string)->(msg:string)",
    ),
  )
  svc.bind("example.echo.Echo", c => @varlink.reply(parameters=c.parameters))
  svc
}

///|
async test "TCP discovery, failed lookup, local rejection, oneway and pipeline" {
  let svc = echo()
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    let unknown = try {
      ignore(peer.discover("not.here"))
      false
    } catch {
      @transport.RemoteFailure(name, params) =>
        name == "org.varlink.service.InterfaceNotFound" &&
        params == { "interface": "not.here" }
      e => raise e
    }
    assert_true(unknown)
    let schema = peer.discover("example.echo")
    assert_eq(schema.name, "example.echo")
    let target = "example.echo.Echo"
    let bad = try {
      peer.send(@varlink.call(target, parameters={ "msg": null }))
      false
    } catch {
      @varlink.ProtocolError(_) => true
      e => raise e
    }
    assert_true(bad && !peer.client.is_closed())
    peer.send(
      @varlink.call(target, oneway=true, parameters={ "msg": "silent" }),
    )
    assert_true(peer.receive().is_empty())
    for text in ["first", "second", "third"] {
      peer.send(@varlink.call(target, parameters={ "msg": Json::string(text) }))
    }
    let busy = try {
      ignore(peer.discover("another.domain"))
      false
    } catch {
      @transport.BusyPeer => true
      e => raise e
    }
    assert_true(busy)
    assert_eq(peer.discover("example.echo").source, schema.source)
    let messages = []
    while peer.client.pending() > 0 {
      for d in peer.receive() {
        guard d.response.parameters is Object(p) &&
          p.get("msg") is Some(String(text)) else {
          fail("no echo")
        }
        messages.push(text)
      }
    }
    assert_eq(messages, ["first", "second", "third"])
    peer.client.finish()
  })
}

///|
async test "TCP wrong discovery name is not installed" {
  loopback(
    conn => {
      ignore(conn.read_until("\u{0}"))
      conn.write(
        @varlink.frame({
          "parameters": { "description": "interface unexpected.name" },
        }),
      )
    },
    peer => {
      let rejected = try {
        ignore(peer.discover("example.echo"))
        false
      } catch {
        @transport.UnexpectedInterface(want, got) =>
          want == "example.echo" && got == "unexpected.name"
        e => raise e
      }
      assert_true(rejected)
      assert_true(peer.client.contract("unexpected.name") is None)
      assert_true(peer.client.contract("example.echo") is None)
    },
  )
}

///|
async test "TCP incomplete payload or missing final message closes the peer" {
  for partial in [b"", b"{\"parameters\":"] {
    loopback(
      conn => {
        ignore(conn.read_until("\u{0}"))
        conn.write(
          @varlink.frame({
            "parameters": {
              "vendor": "v",
              "product": "p",
              "version": "1",
              "url": "u",
              "interfaces": [],
            },
            "continues": true,
          }) +
          partial,
        )
      },
      peer => {
        peer.send(@varlink.call("org.varlink.service.GetInfo", more=true))
        assert_true(peer.receive()[0].response.continues)
        let message = try {
          ignore(peer.receive())
          ""
        } catch {
          @varlink.ProtocolError(reason) => reason
          e => raise e
        }
        assert_eq(
          message,
          if partial.is_empty() {
            "missing final reply"
          } else {
            "partial frame at EOF"
          },
        )
        assert_true(peer.client.is_closed())
        assert_eq(peer.client.pending(), 0)
      },
    )
  }
}

///|
async test "broken writer discards every pending slot and prevents reuse" {
  let (reader, writer) = @io.pipe()
  reader.close()
  defer writer.close()
  let peer = @transport.Peer::new(reader, writer)
  let c = @varlink.call("org.varlink.service.GetInfo")
  ignore(peer.client.send(c))
  let failed = try {
    peer.send(c)
    false
  } catch {
    _ => true
  }
  assert_true(failed && peer.client.is_closed())
  assert_eq(peer.client.pending(), 0)
  let rejected = try {
    peer.send(c)
    false
  } catch {
    @varlink.ProtocolError(_) => true
    e => raise e
  }
  assert_true(rejected)
}

///|
async test "TCP pipelined oneway errors, stream termination and single reply fallback" {
  let svc = echo()
  svc.register(
    @varlink.parse(
      "interface example.events\nmethod Watch()->(seq:int)\nmethod Blocked()->()",
    ),
  )
  svc.bind("example.events.Blocked", _ => @varlink.denied())
  svc.stream("example.events.Watch", _ => {
    let mut n = 0
    () => {
      n += 1
      if n == 3 {
        @varlink.denied()
      } else {
        @varlink.reply(
          parameters={ "seq": Json::number(n.to_double()) },
          continues=true,
        )
      }
    }
  })
  loopback(conn => ignore(@transport.serve(svc, conn, conn)), peer => {
    ignore(peer.discover("example.events"))
    ignore(peer.discover("example.echo"))
    peer.send(@varlink.call("example.events.Blocked", oneway=true))
    peer.send(@varlink.call("example.events.Watch", more=true))
    peer.send(
      @varlink.call(
        "example.echo.Echo",
        parameters={ "msg": "next" },
        more=true,
      ),
    )
    let deliveries = []
    while peer.client.pending() > 0 {
      for d in peer.receive() {
        deliveries.push(d)
      }
    }
    assert_eq(deliveries.map(d => d.target), [
      "example.events.Watch", "example.events.Watch", "example.events.Watch", "example.echo.Echo",
    ])
    assert_true(deliveries[0].response.parameters == { "seq": 1 })
    assert_true(deliveries[1].response.parameters == { "seq": 2 })
    assert_eq(
      deliveries[2].response.error,
      Some("org.varlink.service.PermissionDenied"),
    )
    assert_true(deliveries[3].response.parameters == { "msg": "next" })
    peer.client.finish()
  })
}
