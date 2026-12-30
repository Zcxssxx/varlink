///|
test "two checked sessions share a service without sharing replies or stream state" {
  let service : @varlink.Service = @certification.service()
  let schema = @varlink.parse(@certification.contract)
  let clients = [
    @varlink.Client::checked([schema]),
    @varlink.Client::checked([schema]),
  ]
  let servers = clients.map(_ => @varlink.Server::new(service))
  let sessions : Array[@certification.Session] = clients.map(_ => {
    @certification.Session::new()
  })
  let ids = []
  for i, client in clients {
    servers[i].feed(client.send(@certification.start()))
  }
  // Alternate at every frame, including all ten items of each Test10.
  for turn in 0..<21 {
    for i, client in clients {
      guard servers[i].next() is Some(frame) else { fail("missing reply") }
      let end = frame.length() - 1
      assert_true(client.feed(frame[:end]).is_empty())
      guard client.feed(frame[end:]) is [delivery] else {
        fail("wrong reply count")
      }
      if turn == 0 {
        guard delivery.response.parameters is Object(p) &&
          p.get("client_id") is Some(String(id)) else {
          fail("missing session id")
        }
        ids.push(id)
      }
      let calls = sessions[i].advance(delivery)
      for packet in client.send_batch(calls) {
        servers[i].feed(packet)
      }
    }
  }
  assert_true(ids[0] != ids[1])
  for i, session in sessions {
    assert_true(session.passed())
    assert_true(servers[i].next() is None)
    clients[i].finish()
    servers[i].finish()
  }
}
