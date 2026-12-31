///|
/// Pump a single connection. The caller owns the handles and takes them back
/// after upgrade, together with any bytes already read beyond the handshake.
pub async fn serve(
  service : @varlink.Service,
  reader : &@io.Reader,
  writer : &@io.Writer,
  limit~ : Int32 = 16777216,
) -> Array[Bytes]? {
  let server = @varlink.Server::new(service, limit~)
  while reader.read_some() is Some(chunk) {
    server.feed(chunk)
    while server.next() is Some(data) {
      writer.write(data)
      if server.upgraded {
        return Some(server.take_tail())
      }
    }
  }
  server.finish()
  None
}

///|
/// Client adapter for a pair of borrowed native streams. The caller owns their lifetime.
pub struct Peer {
  client : @varlink.Client
  priv reader : &@io.Reader
  priv writer : &@io.Writer
  priv mut sending : Bool
  priv mut reading : Bool
}

///|
/// Create a peer with envelope and ordering checks only.
pub fn Peer::new(
  reader : &@io.Reader,
  writer : &@io.Writer,
  limit~ : Int32 = 16777216,
) -> Peer {
  {
    client: @varlink.Client::new(limit~),
    reader,
    writer,
    sending: false,
    reading: false,
  }
}

///|
/// Start with a checked client. Additional contracts can be fetched on demand.
pub fn Peer::checked(
  reader : &@io.Reader,
  writer : &@io.Writer,
  interfaces~ : Array[@varlink.Interface] = [],
  limit~ : Int32 = 16777216,
) -> Peer raise @varlink.DefinitionError {
  {
    client: @varlink.Client::checked(interfaces, limit~),
    reader,
    writer,
    sending: false,
    reading: false,
  }
}

///|
/// Write one complete request. Await each write before starting the next one.
pub async fn Peer::send(self : Peer, request : @varlink.Call) -> Unit {
  if self.sending {
    fail("concurrent writes on a single peer")
  }
  self.sending = true
  defer {
    self.sending = false
  }
  self.write_request(request)
}

///|
async fn Peer::write_request(self : Peer, request : @varlink.Call) -> Unit {
  // Local validation can fail without touching the transport or other calls.
  let packet = self.client.send(request)
  errdefer self.client.abort()
  self.writer.write(packet)
}

///|
/// Read until at least one complete reply arrives. Oneway never waits for input.
/// A trailing protocol error is available via client.check_error after the
/// successful prefix, and is raised before any subsequent read.
pub async fn Peer::receive(self : Peer) -> Array[@varlink.Delivery] {
  self.client.check_error()
  if self.reading || self.client.is_closed() || self.client.upgraded {
    fail("peer cannot receive")
  }
  if self.client.pending() == 0 {
    return []
  }
  self.reading = true
  defer {
    self.reading = false
  }
  self.read_batch()
}

///|
async fn Peer::read_batch(self : Peer) -> Array[@varlink.Delivery] {
  self.client.check_error()
  errdefer self.client.abort()
  while self.reader.read_some() is Some(chunk) {
    let batch = self.client.feed(chunk)
    if !batch.is_empty() {
      return batch
    }
  }
  self.client.finish()
  []
}
