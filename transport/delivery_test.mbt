///|
async fn scripted_replies(
  requests : Int32,
  chunks : Array[Bytes],
  run : async (@transport.Peer) -> Unit,
) -> Unit {
  let (inbox, tx) = @io.pipe()
  let (rx, outbox) = @io.pipe()
  defer inbox.close()
  defer tx.close()
  defer rx.close()
  defer outbox.close()
  let peer = @transport.Peer::new(rx, tx)
  @async.with_timeout(4000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        for _ in 0..<requests {
          ignore(inbox.read_until("\u{0}"))
        }
        for chunk in chunks {
          outbox.write(chunk)
          // Keep the pipe open: a recorded protocol error needs no EOF or extra read.
        }
      })
      run(peer)
    })
  })
}

///|
async test "pipeline callbacks see the same prefix before a malformed reply in one or two reads" {
  let good = @varlink.reply(parameters={ "v": 1 }).encode()
  let bad = b"not-json\x00"
  for chunks in [[good + bad], [good, bad]] {
    scripted_replies(2, chunks, peer => {
      let seen = []
      let reason = try {
        peer.pipeline([read_counter(), read_counter()], (i, d) => {
          assert_true(d.response.parameters == { "v": 1 })
          seen.push(i)
        })
        ""
      } catch {
        @varlink.ProtocolError(s) => s
        e => raise e
      }
      assert_eq(reason, "invalid UTF-8 or JSON")
      assert_eq(seen, [0])
      assert_true(peer.client.is_closed())
      assert_eq(peer.client.pending(), 0)
    })
  }
}

///|
async test "stream emits intermediate items once before a corrupt terminal reply" {
  let next = @varlink.reply(parameters={ "v": 1 }, continues=true).encode()
  let bad = b"{\"error\":true}\x00"
  for chunks in [[next + bad], [next, bad]] {
    scripted_replies(1, chunks, peer => {
      let seen = []
      let reason = try {
        ignore(
          peer.stream("example.counter.Watch", item => {
            seen.push(item.parameters)
          }),
        )
        ""
      } catch {
        @varlink.ProtocolError(s) => s
        e => raise e
      }
      assert_eq(reason, "invalid error")
      assert_true(seen == [{ "v": 1 }])
      assert_true(peer.client.is_closed())
    })
  }
}

///|
async test "manual receive returns the valid reply then reports the original error without blocking" {
  scripted_replies(2, [b"{}\x00[]\x00"], peer => {
    peer.send(read_counter())
    peer.send(read_counter())
    let received = peer.receive()
    assert_eq(received.length(), 1)
    assert_eq(received[0].target, "example.counter.Read")
    assert_true(peer.client.is_closed())
    let reason = try {
      ignore(peer.receive())
      ""
    } catch {
      @varlink.ProtocolError(s) => s
      e => raise e
    }
    assert_eq(reason, "expected reply")
  })
}

///|
async test "unsolicited bytes after the final callback still fail the pipeline" {
  scripted_replies(1, [b"{}\x00{"], peer => {
    let seen = []
    let reason = try {
      peer.pipeline([read_counter()], (index, _) => seen.push(index))
      ""
    } catch {
      @varlink.ProtocolError(s) => s
      e => raise e
    }
    assert_eq(seen, [0])
    assert_eq(reason, "unsolicited reply")
    assert_true(peer.client.is_closed())
  })
}

///|
async test "a valid remote error and the following success leave the pipeline open" {
  let data = @varlink.denied().encode() + b"{}\x00"
  scripted_replies(2, [data], peer => {
    let seen = []
    peer.pipeline([read_counter(), read_counter()], (_, d) => {
      seen.push(d.response.error)
    })
    assert_eq(seen, [Some("org.varlink.service.PermissionDenied"), None])
    assert_true(!peer.client.is_closed())
    peer.client.check_error()
    peer.client.finish()
  })
}
