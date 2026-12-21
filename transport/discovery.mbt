///|
/// Discovery could not start, the peer returned a fault, or the interface name did not match.
#derive(Debug)
pub suberror DiscoveryError {
  UncheckedPeer
  BusyPeer
  InvalidInterfaceName(String)
  RemoteFailure(String, Json)
  UnexpectedInterface(String, String)
}

///|
/// Discover an interface on an idle checked peer. Never replace an installed
/// contract, and never consume another caller's queued reply.
pub async fn Peer::discover(self : Peer, name : String) -> @varlink.Interface {
  if !@varlink.valid_interface(name) {
    raise InvalidInterfaceName(name)
  }
  guard self.client.contract("org.varlink.service") is Some(_) else {
    raise UncheckedPeer
  }
  if self.client.contract(name) is Some(schema) {
    return schema
  }
  if self.reading || self.sending || self.client.pending() != 0 {
    raise BusyPeer
  }
  self.reading = true
  self.sending = true
  defer {
    self.reading = false
    self.sending = false
  }
  let target = "org.varlink.service.GetInterfaceDescription"
  self.write_request(
    @varlink.call(target, parameters={ "interface": Json::string(name) }),
  )
  let batch = self.read_batch()
  guard batch is [delivery] && delivery.target == target else {
    fail("invalid discovery response")
  }
  let response = delivery.response
  if response.error is Some(e) {
    raise RemoteFailure(e, response.parameters)
  }
  guard response.parameters is Object(p) &&
    p.get("description") is Some(String(source)) else {
    fail("missing description")
  }
  let schema = @varlink.parse(source)
  if schema.name != name {
    raise UnexpectedInterface(name, schema.name)
  }
  self.client.register(schema)
  schema
}
