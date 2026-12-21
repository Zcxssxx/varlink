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
pub async fn Peer::discover(
  self : Peer,
  name : String,
  timeout_ms? : Int32,
) -> @varlink.Interface {
  if !@varlink.valid_interface(name) {
    raise InvalidInterfaceName(name)
  }
  guard self.client.contract("org.varlink.service") is Some(_) else {
    raise UncheckedPeer
  }
  if self.client.contract(name) is Some(schema) {
    return schema
  }
  let target = "org.varlink.service.GetInterfaceDescription"
  let response = self.request(
    target,
    parameters={ "interface": Json::string(name) },
    timeout_ms?,
  )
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
