///|
async fn serve(service : @varlink.Service, conn : @socket.Tcp) -> Unit {
  defer conn.close()
  ignore(@transport.serve(service, conn, conn))
}

///|
async fn certify(addr : @socket.Addr) -> Unit {
  let conn = @socket.Tcp::connect(addr)
  defer conn.close()
  let peer = @transport.Peer::checked(conn, conn)
  ignore(peer.discover("org.varlink.certification", timeout_ms=5000))
  let session = @certification.Session::new()
  peer.send(@certification.start())
  while !session.passed() {
    for delivery in peer.receive() {
      for c in session.advance(delivery) {
        peer.send(c)
      }
    }
    peer.client.check_error()
  }
  peer.client.finish()
  println("Test01-Test11 passed | 10 stream replies | End all_ok=true")
}

///|
async fn info(addr : @socket.Addr) -> Unit {
  let conn = @socket.Tcp::connect(addr)
  defer conn.close()
  let peer = @transport.Peer::checked(conn, conn)
  let metadata = peer.get_info(timeout_ms=5000)
  println("\{metadata.vendor} / \{metadata.product} \{metadata.version}")
  println(metadata.url)
  for name in metadata.interfaces {
    println("  \{name}")
  }
  peer.client.finish()
}

///|
async fn catalog(addr : @socket.Addr) -> Unit {
  let conn = @socket.Tcp::connect(addr)
  defer conn.close()
  let peer = @transport.Peer::checked(conn, conn)
  let metadata = peer.get_info(timeout_ms=5000)
  let schemas = peer.discover_many(metadata.interfaces, timeout_ms=5000)
  for schema in schemas {
    let mut methods = 0
    let mut types = 0
    let mut errors = 0
    for _, declaration in schema.members {
      match declaration {
        Method(_, _) => methods += 1
        Type(_) => types += 1
        Fault(_) => errors += 1
      }
    }
    println("\{schema.name} methods=\{methods} types=\{types} errors=\{errors}")
  }
  peer.client.finish()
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
      @stdio.stdout.write("Listening on \{listener.addr}\n")
      listener.run_forever((conn, _) => serve(svc, conn), allow_failure=true)
    }
    Some("client") => certify(addr)
    Some("info") => info(addr)
    Some("catalog") => catalog(addr)
    _ => fail("use server, info, catalog or client [127.0.0.1:24816]")
  }
}
