///|
fn exchange(mode : String) -> Unit raise {
  let s = @varlink.Server::new(service())
  let c = @varlink.Client::new()
  let session = Session::new()
  s.feed(c.send(start()))
  let mut responses = 0
  let mut sent = 1
  while s.next() is Some(bytes) {
    for d in c.feed(bytes) {
      responses += 1
      if mode == "reply" && d.target == prefix + "Test11" {
        assert_eq(d.response.error, Some(prefix + "CertificationError"))
        return
      }
      if mode == "bad list" && d.target == prefix + "End" {
        assert_eq(d.response.error, Some(prefix + "ClientIdError"))
        return
      }
      for request in session.advance(d) {
        sent += 1
        let mut outbound = request
        if request.target == prefix + "Test10" && mode == "omitted" {
          guard request.parameters is Object(p) &&
            p.get("mytype") is Some(Object(t)) else {
            fail("missing test value")
          }
          t.remove("nullable")
          t.remove("nullable_array_struct")
        }
        if request.target == prefix + "Test11" {
          assert_true(request.oneway)
          if mode == "reply" {
            outbound = @varlink.call(
              request.target,
              parameters=request.parameters,
            )
          } else if mode == "bad list" && request.parameters is Object(p) {
            p["last_more_replies"] = []
          }
        }
        s.feed(c.send(outbound))
      }
    }
  }
  assert_true(mode == "normal" || mode == "omitted")
  assert_true(session.passed())
  assert_eq(responses, 21)
  assert_eq(sent, 13)
  c.finish()
  s.finish()
}

///|
test "Start through Test01–Test11 and End with explicit null" {
  exchange("normal")
}

///|
test "Test10 accepts omitted optional fields" {
  exchange("omitted")
}

///|
test "Test11 rejects a request without oneway" {
  exchange("reply")
}

///|
test "bad Test11 still emits nothing and End detects invalid session" {
  exchange("bad list")
}

///|
test "unknown client and out of order certification call" {
  let s = @varlink.Server::new(service())
  s.feed(
    @varlink.call(prefix + "Test01", parameters={ "client_id": "missing" }).encode(),
  )
  let d = @varlink.Framer::new()
  assert_eq(
    @varlink.Reply::decode(d.feed(s.next().unwrap())[0]).error,
    Some(prefix + "ClientIdError"),
  )
  s.feed(start().encode())
  let params = @varlink.Reply::decode(d.feed(s.next().unwrap())[0]).parameters
  s.feed(@varlink.call(prefix + "End", parameters=params).encode())
  assert_eq(
    @varlink.Reply::decode(d.feed(s.next().unwrap())[0]).error,
    Some(prefix + "CertificationError"),
  )
}
