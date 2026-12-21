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
  self.discover_many([name], timeout_ms?)[0]
}

///|
/// Fetch each uncached interface once, returning contracts in input order
/// including repetitions. Drain all replies before interpreting remote errors.
/// Only install new definitions after every returned contract has passed.
pub async fn Peer::discover_many(
  self : Peer,
  names : Array[String],
  timeout_ms? : Int32,
) -> Array[@varlink.Interface] {
  let order = names.copy()
  for name in order {
    if !@varlink.valid_interface(name) {
      raise InvalidInterfaceName(name)
    }
  }
  guard self.client.contract("org.varlink.service") is Some(_) else {
    raise UncheckedPeer
  }
  let resolved = Map([])
  let missing = []
  let seen = Set([])
  for name in order {
    if seen.contains(name) {
      continue
    }
    seen.insert(name)
    if self.client.contract(name) is Some(schema) {
      resolved[name] = schema
    } else {
      missing.push(name)
    }
  }
  if !missing.is_empty() {
    let calls = missing.map(name => {
      @varlink.call("org.varlink.service.GetInterfaceDescription", parameters={
        "interface": Json::string(name),
      })
    })
    let replies = []
    self.pipeline(calls, (_, d) => replies.push(d.response), timeout_ms?)
    let staged = []
    for i, name in missing {
      let schema = check_description(name, replies[i])
      staged.push(schema)
      resolved[name] = schema
    }
    self.client.register_many(staged)
  }
  order.map(name => resolved[name])
}

///|
fn check_description(
  name : String,
  response : @varlink.Reply,
) -> @varlink.Interface raise {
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
  schema
}
