///|
/// The standard discovery methods and error schemas installed on each service.
pub let service_idl : String =
  #|interface org.varlink.service
  #|method GetInfo() -> (vendor:string, product:string, version:string, url:string, interfaces:[]string)
  #|method GetInterfaceDescription(interface:string) -> (description:string)
  #|error InterfaceNotFound(interface:string)
  #|error MethodNotFound(method:string)
  #|error MethodNotImplemented(method:string)
  #|error InvalidParameter(parameter:string)
  #|error PermissionDenied()
  #|error ExpectedMore()

///|
/// Registry of contracts and handlers. Create one Server for each connected peer.
pub struct Service {
  priv contracts : Map[String, Interface]
  priv routes : Map[String, (Call) -> () -> Reply]
  priv upgrades : Map[String, Bool]
}

///|
fn missing(name : String) -> Reply {
  reply(error="org.varlink.service.InterfaceNotFound", parameters={
    "interface": Json::string(name),
  })
}

///|
fn invalid_parameter(path : String) -> Reply {
  reply(error="org.varlink.service.InvalidParameter", parameters={
    "parameter": Json::string(path),
  })
}

///|
/// Return PermissionDenied after an application access check fails.
pub fn denied() -> Reply {
  reply(error="org.varlink.service.PermissionDenied")
}

///|
/// Return ExpectedMore when a method requires a streaming request.
pub fn expected_more() -> Reply {
  reply(error="org.varlink.service.ExpectedMore")
}

///|
/// Create a registry and expose metadata through org.varlink.service.GetInfo.
pub fn Service::new(
  vendor~ : String,
  product~ : String,
  version~ : String,
  url~ : String,
) -> Service raise DefinitionError {
  let standard = parse(service_idl)
  let contracts = Map([(standard.name, standard)])
  let svc : Service = { contracts, routes: Map([]), upgrades: Map([]), }
  svc.bind("org.varlink.service.GetInfo", _ => {
    reply(parameters={
      "vendor": Json::string(vendor),
      "product": Json::string(product),
      "version": Json::string(version),
      "url": Json::string(url),
      "interfaces": Json::array(contracts.keys().map(Json::string).to_array()),
    })
  })
  svc.bind("org.varlink.service.GetInterfaceDescription", c => {
    guard c.parameters is Object(m) && m.get("interface") is Some(String(name)) else {
      return invalid_parameter("interface")
    }
    match contracts.get(name) {
      Some(schema) =>
        reply(parameters={ "description": Json::string(schema.source) })
      None => missing(name)
    }
  })
  svc
}

///|
/// Install a parsed interface, rejecting duplicate interface names.
pub fn Service::register(
  self : Service,
  schema : Interface,
) -> Unit raise DefinitionError {
  if self.contracts.contains(schema.name) {
    raise InvalidDefinition(1, "duplicate interface " + schema.name)
  }
  self.contracts[schema.name] = schema
}

///|
/// A stream handler creates a fresh producer for each invocation.
pub fn Service::stream(
  self : Service,
  target : String,
  handler : (Call) -> () -> Reply,
) -> Unit {
  self.routes[target] = handler
  self.upgrades.remove(target)
}

///|
/// Install a unary handler. Only stream handlers may return continues=true. Opt in to upgrade explicitly.
pub fn Service::bind(
  self : Service,
  target : String,
  handler : (Call) -> Reply,
  upgrade~ : Bool = false,
) -> Unit {
  self.routes[target] = c => {
    let result = handler(c)
    // Only stream() supplies a producer that can advance to another item.
    if c.more && result.continues {
      () => invalid_parameter("continues")
    } else {
      () => result
    }
  }
  if upgrade {
    self.upgrades[target] = true
  } else {
    self.upgrades.remove(target)
  }
}

///|
fn normalized(value : Json) -> Json {
  if value is Null {
    Json::empty_object()
  } else {
    value
  }
}

///|
fn invalid_reply(
  contracts : Map[String, Interface],
  schema : Interface,
  output : Shape,
  r : Reply,
) -> String? {
  let parameters = normalized(r.parameters)
  if r.error is Some(e) {
    if r.continues {
      return Some("continues")
    }
    let (name, key) = qualified(e) catch { _ => return Some("error") }
    guard (name == schema.name || name == "org.varlink.service") &&
      contracts.get(name) is Some(owner) &&
      owner.members.get(key) is Some(Fault(fields)) else {
      return Some("error")
    }
    return owner.invalid(fields, parameters)
  }
  schema.invalid(output, parameters)
}

///|
fn Service::dispatch(
  self : Service,
  c : Call,
) -> (() -> Reply) raise ProtocolError {
  let (domain, key) = qualified(c.target)
  guard self.contracts.get(domain) is Some(schema) else {
    return () => missing(domain)
  }
  guard schema.members.get(key) is Some(Method(input, output)) else {
    return () => {
      reply(error="org.varlink.service.MethodNotFound", parameters={
        "method": Json::string(c.target),
      })
    }
  }
  if c.conflicting_flags() {
    return () => invalid_parameter("flags")
  }
  let params = normalized(c.parameters)
  if schema.invalid(input, params) is Some(path) {
    return () => invalid_parameter(path)
  }
  guard self.routes.get(c.target) is Some(handler) else {
    return () => {
      reply(error="org.varlink.service.MethodNotImplemented", parameters={
        "method": Json::string(c.target),
      })
    }
  }
  if c.upgrade && !self.upgrades.contains(c.target) {
    return () => invalid_parameter("upgrade")
  }
  let produce = handler({ ..c, parameters: params, })
  () => {
    let result = produce()
    if result.continues && !c.more {
      expected_more()
    } else if invalid_reply(self.contracts, schema, output, result)
      is Some(path) {
      invalid_parameter(path)
    } else {
      result
    }
  }
}
