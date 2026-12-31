///|
fn incoming_client() -> Client raise {
  Client::checked(
    [
      parse(
        "interface demo.values\nmethod Watch()->(v:int)\nmethod Read()->(v:int)",
      ),
    ],
    limit=128,
  )
}

///|
test "good replies before a broken queued frame survive every chunk split" {
  let first = reply(parameters={ "v": 1 }, continues=true).encode()
  let terminal = reply(parameters={ "v": 2 }).encode()
  for
    bad in [
      b"not-json\x00",
      b"\"\xff\"\x00",
      b"\x00",
      b"[]\x00",
      b"{\"continues\":true}\x00",
      b"{\"parameters\":{\"v\":false}}\x00",
      b"{\"error\":\"demo.values.Unknown\"}\x00",
      @utf8.encode("x".repeat(129)),
    ] {
    // The frame after the corrupt one must never be delivered.
    let data = first + terminal + bad + terminal
    for cut in 0..<=data.length() {
      let client = incoming_client()
      ignore(
        client.send_batch([
          call("demo.values.Watch", more=true),
          call("demo.values.Read"),
        ]),
      )
      let seen = []
      let failed = try {
        for chunk in [data[:cut], data[cut:]] {
          for d in client.feed(chunk) {
            seen.push(d)
          }
        }
        client.finish()
        false
      } catch {
        ProtocolError(_) => true
      }
      assert_true(failed && client.is_closed())
      assert_eq(seen.length(), 2)
      assert_eq(seen.map(d => d.target), [
        "demo.values.Watch", "demo.values.Watch",
      ])
      assert_true(
        seen[0].response.continues && seen[0].response.parameters == { "v": 1 },
      )
      assert_true(
        !seen[1].response.continues && seen[1].response.parameters == { "v": 2 },
      )
      assert_eq(client.pending(), 0)
      broken(() => ignore(client.send(call("demo.values.Read"))))
    }
  }
}

///|
test "fatal reply errors are immediate without a prefix and remain observable after abort" {
  for prefix in [false, true] {
    let client = incoming_client()
    let read = call("demo.values.Read")
    ignore(client.send_batch([read, read]))
    let invalid = reply(parameters={ "v": false }).encode()
    let expected = "demo.values.Read invalid reply at v"
    if prefix {
      let seen = client.feed(denied().encode() + invalid)
      assert_eq(seen.length(), 1)
      assert_eq(
        seen[0].response.error,
        Some("org.varlink.service.PermissionDenied"),
      )
    } else {
      let message = try {
        ignore(client.feed(invalid))
        ""
      } catch {
        ProtocolError(s) => s
      }
      assert_eq(message, expected)
    }
    assert_true(client.is_closed())
    assert_eq(client.pending(), 0)
    for action in 0..<5 {
      let message = try {
        match action {
          0 => client.check_error()
          1 => ignore(client.feed(b""))
          2 => ignore(client.send(read))
          3 => ignore(client.send_batch([read]))
          _ => client.finish()
        }
        ""
      } catch {
        ProtocolError(s) => s
      }
      assert_eq(message, expected)
    }
  }
}

///|
test "a legal remote fault terminates only its own request at every split" {
  let data = denied().encode() + reply(parameters={ "v": 3 }).encode()
  for cut in 0..<=data.length() {
    let client = incoming_client()
    ignore(
      client.send_batch([
        call("demo.values.Watch", more=true),
        call("demo.values.Read"),
      ]),
    )
    let seen = client.feed(data[:cut]) + client.feed(data[cut:])
    assert_eq(seen.length(), 2)
    assert_eq(
      seen[0].response.error,
      Some("org.varlink.service.PermissionDenied"),
    )
    assert_eq(seen[1].target, "demo.values.Read")
    assert_true(seen[1].response.parameters == { "v": 3 })
    assert_true(!client.is_closed())
    client.finish()
  }
}

///|
test "a truncated next reply fails at EOF after delivering the previous frame" {
  let client = incoming_client()
  ignore(
    client.send_batch([call("demo.values.Read"), call("demo.values.Read")]),
  )
  let seen = client.feed(reply(parameters={ "v": 3 }).encode() + b"{")
  assert_eq(seen.length(), 1)
  assert_eq(client.pending(), 1)
  let reason = try {
    client.finish()
    ""
  } catch {
    ProtocolError(s) => s
  }
  assert_eq(reason, "partial frame at EOF")
  assert_true(client.is_closed())
  assert_eq(client.pending(), 0)
}
