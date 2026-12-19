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
pub struct Peer {
  client : @varlink.Client
  priv reader : &@io.Reader
  priv writer : &@io.Writer
}

///|
pub fn Peer::new(
  reader : &@io.Reader,
  writer : &@io.Writer,
  limit~ : Int32 = 16777216,
) -> Peer {
  { client: @varlink.Client::new(limit~), reader, writer, }
}

///|
pub async fn Peer::send(self : Peer, request : @varlink.Call) -> Unit {
  self.writer.write(self.client.send(request))
}

///|
/// Read until at least one complete reply arrives. Oneway never waits for input.
pub async fn Peer::receive(self : Peer) -> Array[@varlink.Delivery] {
  if self.client.pending() == 0 {
    return []
  }
  while self.reader.read_some() is Some(chunk) {
    let batch = self.client.feed(chunk)
    if !batch.is_empty() {
      return batch
    }
  }
  self.client.finish()
  []
}
