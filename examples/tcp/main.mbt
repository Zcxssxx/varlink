///|
async fn serve(service : @varlink.Service, conn : @socket.Tcp) -> Unit {
  defer conn.close()
  let server = @varlink.Server::new(service)
  while conn.read_some() is Some(chunk) {
    server.feed(chunk)
    while server.next() is Some(data) {
      conn.write(data)
    }
  }
  server.finish()
}

///|
async fn certify(addr : @socket.Addr) -> Unit {
  let conn = @socket.Tcp::connect(addr)
  defer conn.close()
  let client = @varlink.Client::new()
  let session = @certification.Session::new()
  conn.write(client.send(@certification.start()))
  while !session.passed() {
    guard conn.read_some() is Some(chunk) else { fail("unexpected EOF") }
    for delivery in client.feed(chunk) {
      for c in session.advance(delivery) {
        conn.write(client.send(c))
      }
    }
  }
  client.finish()
  println("Test01-Test11 passed | 10 stream replies | End all_ok=true")
}

///|
async fn main {
  let args = @env.args()
  let addr = @socket.Addr::parse(args.get(2).unwrap_or("127.0.0.1:24816"))
  match args.get(1) {
    Some("server") => {
      let svc = @certification.service()
      let listener = @socket.TcpServer(addr, reuse_addr=true)
      defer listener.close()
      println("Listening on \{addr}")
      listener.run_forever((conn, _) => serve(svc, conn), allow_failure=true)
    }
    Some("client") => certify(addr)
    _ => fail("use server or client [127.0.0.1:24816]")
  }
}
