///|
/// Byte chunks stay unparsed until the preceding call has finished.
pub struct Server {
  priv service : Service
  priv decoder : Framer
  priv chunks : @deque.Deque[Bytes]
  priv mut offset : Int32
  priv mut active : (() -> Reply)?
  priv mut accepting : Bool
  priv mut closed : Bool
  mut upgraded : Bool
}

///|
/// Start a connection. The size limit applies to each incoming request.
pub fn Server::new(service : Service, limit~ : Int32 = 16777216) -> Server {
  {
    service,
    decoder: Framer::new(limit~),
    chunks: @deque.Deque([]),
    offset: 0,
    active: None,
    accepting: false,
    closed: false,
    upgraded: false,
  }
}

///|
/// Queue bytes for ordered dispatch. Drain next() before reading additional chunks.
pub fn Server::feed(self : Server, data : Bytes) -> Unit raise ProtocolError {
  if self.closed || self.upgraded {
    raise ProtocolError("not a Varlink stream")
  }
  if !data.is_empty() {
    self.chunks.push_back(data)
  }
}

///|
fn Server::read_call(self : Server) -> Call? raise ProtocolError {
  while self.chunks.front() is Some(chunk) {
    let b = chunk[self.offset]
    self.offset += 1
    if self.offset == chunk.length() {
      ignore(self.chunks.pop_front())
      self.offset = 0
    }
    if self.decoder.push(b) is Some(value) {
      let request = decode_request(value) catch {
        e => {
          // An addressed oneway frame with malformed options must not
          // dispatch a handler or interfere with subsequent calls.
          guard value is Object(m) &&
            m.get("oneway") is Some(True) &&
            m.get("method") is Some(String(target)) else {
            raise e
          }
          ignore(qualified(target))
          continue
        }
      }
      return Some(request)
    }
  }
  None
}

///|
fn Server::poll(self : Server) -> Bytes? raise ProtocolError {
  for ;; {
    if self.active is Some(produce) {
      let r = produce()
      let data = r.encode()
      if !r.continues {
        self.active = None
        self.upgraded = self.accepting && r.error == None
      }
      return Some(data)
    }
    guard self.read_call() is Some(c) else { return None }
    let produce = self.service.dispatch(c)
    if c.oneway {
      ignore(produce())
    } else {
      self.active = Some(produce)
      self.accepting = c.upgrade
    }
  }
}

///|
/// Pull and write one complete reply at a time. None requests more input.
pub fn Server::next(self : Server) -> Bytes? raise ProtocolError {
  if self.closed {
    raise ProtocolError("closed stream")
  }
  if self.upgraded {
    return None
  }
  errdefer {
    self.closed = true
  }
  self.poll()
}

///|
/// After upgrade, take all bytes already read past the request in their original order.
pub fn Server::take_tail(self : Server) -> Array[Bytes] raise ProtocolError {
  if !self.upgraded {
    raise ProtocolError("upgrade not accepted")
  }
  let out = []
  while self.chunks.pop_front() is Some(b) {
    out.push(b[self.offset:].to_owned())
    self.offset = 0
  }
  out
}

///|
/// Signal EOF after draining replies. Reject undrained work or a truncated request.
pub fn Server::finish(self : Server) -> Unit raise ProtocolError {
  self.closed = true
  if self.active is Some(_) || !self.chunks.is_empty() {
    raise ProtocolError("undrained calls")
  }
  self.decoder.finish()
}

///|
/// A reply paired with its original call target, including intermediate stream items.
pub struct Delivery {
  target : String
  response : Reply
}

///|
priv struct Pending {
  target : String
  more : Bool
  upgrade : Bool
  result : (Interface, Shape)?
}

///|
/// Client state for one ordered stream. A successful upgrade leaves opaque data in tail.
pub struct Client {
  priv waiting : @deque.Deque[Pending]
  priv contracts : Map[String, Interface]?
  priv decoder : Framer
  priv mut locked : Bool
  priv mut closed : Bool
  priv mut receive_error : ProtocolError?
  mut upgraded : Bool
  mut tail : Bytes
}

///|
/// Validate envelopes and ordering without requiring installed method schemas.
pub fn Client::new(limit~ : Int32 = 16777216) -> Client {
  {
    waiting: @deque.Deque([]),
    contracts: None,
    decoder: Framer::new(limit~),
    locked: false,
    closed: false,
    receive_error: None,
    upgraded: false,
    tail: b"",
  }
}

///|
/// Start with the standard service contract and any locally trusted interfaces.
pub fn Client::checked(
  interfaces : Array[Interface],
  limit~ : Int32 = 16777216,
) -> Client raise DefinitionError {
  let standard = parse(service_idl)
  let client = {
    ..Client::new(limit~),
    contracts: Some(Map([(standard.name, standard)])),
  }
  for schema in interfaces {
    client.register(schema)
  }
  client
}

///|
/// Install a new contract without changing the meaning of queued calls.
pub fn Client::register(
  self : Client,
  schema : Interface,
) -> Unit raise DefinitionError {
  guard self.contracts is Some(contracts) else {
    raise InvalidDefinition(1, "use Client::checked to install contracts")
  }
  if contracts.contains(schema.name) {
    raise InvalidDefinition(1, "duplicate interface " + schema.name)
  }
  contracts[schema.name] = schema
}

///|
/// Install all contracts together. A duplicate within the batch or against
/// a trusted contract rejects the entire set without replacing any schema.
pub fn Client::register_many(
  self : Client,
  schemas : Array[Interface],
) -> Unit raise DefinitionError {
  guard self.contracts is Some(contracts) else {
    raise InvalidDefinition(1, "use Client::checked to install contracts")
  }
  let staged = Map([])
  for schema in schemas {
    if contracts.contains(schema.name) || staged.contains(schema.name) {
      raise InvalidDefinition(1, "duplicate interface " + schema.name)
    }
    staged[schema.name] = schema
  }
  for name, schema in staged {
    contracts[name] = schema
  }
}

///|
fn Client::expected(
  self : Client,
  c : Call,
) -> (Interface, Shape)? raise ProtocolError {
  guard self.contracts is Some(contracts) else { return None }
  let (name, key) = qualified(c.target)
  guard contracts.get(name) is Some(schema) else {
    raise ProtocolError("unknown interface " + name)
  }
  guard schema.members.get(key) is Some(Method(input, output)) else {
    raise ProtocolError("unknown method " + c.target)
  }
  if schema.invalid(input, normalized(c.parameters)) is Some(path) {
    raise ProtocolError(c.target + " invalid input at " + path)
  }
  Some((schema, output))
}

///|
/// Number of calls still awaiting a terminal reply. Oneway calls never enter the queue.
pub fn Client::pending(self : Client) -> Int32 {
  self.waiting.length()
}

///|
/// Look up an installed schema. Unchecked clients have no contracts.
pub fn Client::contract(self : Client, name : String) -> Interface? {
  guard self.contracts is Some(contracts) else { return None }
  contracts.get(name)
}

///|
/// Drop pending requests after a transport failure. The caller closes the handle.
pub fn Client::abort(self : Client) -> Unit {
  self.closed = true
  self.waiting.clear()
  self.decoder.pending.clear()
}

///|
/// True after EOF, abort or a receive failure. Check upgraded separately for a protocol handoff.
pub fn Client::is_closed(self : Client) -> Bool {
  self.closed
}

///|
fn Client::check_writable(self : Client) -> Unit raise ProtocolError {
  self.check_error()
  if self.closed || self.upgraded || self.locked {
    raise ProtocolError("cannot send")
  }
}

///|
fn Client::prepare(
  self : Client,
  c : Call,
) -> (Bytes, Pending?) raise ProtocolError {
  let result = self.expected(c)
  let data = c.encode()
  if c.oneway {
    return (data, None)
  }
  (data, Some({ target: c.target, more: c.more, upgrade: c.upgrade, result, }))
}

///|
fn Client::enqueue(self : Client, entry : Pending) -> Unit {
  self.waiting.push_back(entry)
  self.locked = entry.upgrade
}

///|
/// Encode a call before queueing it. Write the entire frame or abort the connection.
pub fn Client::send(self : Client, c : Call) -> Bytes raise ProtocolError {
  self.check_writable()
  let (data, entry) = self.prepare(c)
  if entry is Some(p) {
    self.enqueue(p)
  }
  data
}

///|
/// Encode every request before appending any reply slots. A local failure
/// leaves earlier calls intact. Only the last request may ask for upgrade.
/// Write the returned frames in order, aborting the client on write failure.
pub fn Client::send_batch(
  self : Client,
  calls : Array[Call],
) -> Array[Bytes] raise ProtocolError {
  self.check_writable()
  let frames = []
  let entries = []
  for i, c in calls {
    if c.upgrade && i + 1 != calls.length() {
      raise ProtocolError("upgrade must end a batch")
    }
    let (data, entry) = self.prepare(c)
    frames.push(data)
    if entry is Some(p) {
      entries.push(p)
    }
  }
  for entry in entries {
    self.enqueue(entry)
  }
  frames
}

///|
fn Client::receive(
  self : Client,
  data : BytesView,
  out : Array[Delivery],
) -> Unit raise ProtocolError {
  // Even a partial response must already belong to a queued request.
  if !data.is_empty() && self.waiting.is_empty() {
    raise ProtocolError("unsolicited reply")
  }
  for i, b in data {
    if self.decoder.push(b) is Some(value) {
      let c = self.waiting[0]
      let response = Reply::decode(value)
      if response.continues && !c.more {
        raise ProtocolError("unexpected continues")
      }
      if c.result is Some((schema, output)) &&
        self.contracts is Some(contracts) &&
        invalid_reply(contracts, schema, output, response) is Some(path) {
        raise ProtocolError(c.target + " invalid reply at " + path)
      }
      out.push({ target: c.target, response, })
      if !response.continues {
        ignore(self.waiting.pop_front())
        if c.upgrade {
          self.locked = false
          if response.error == None {
            self.upgraded = true
            self.tail = data[i + 1:].to_owned()
            break
          }
        }
        if self.waiting.is_empty() && i + 1 < data.length() {
          raise ProtocolError("unsolicited reply")
        }
      }
    }
  }
}

///|
/// Report the original fatal receive error without consuming it. Call this
/// after processing the deliveries returned by feed, before waiting for I/O.
pub fn Client::check_error(self : Client) -> Unit raise ProtocolError {
  if self.receive_error is Some(e) {
    raise e
  }
}

///|
/// Deliver each validated reply once. A bad frame immediately closes the client.
/// If earlier replies completed in this chunk, return them first and report the
/// fault via check_error, finish or the next feed/send. Otherwise raise now.
pub fn Client::feed(
  self : Client,
  data : BytesView,
) -> Array[Delivery] raise ProtocolError {
  self.check_error()
  if self.closed || self.upgraded {
    raise ProtocolError("not a Varlink stream")
  }
  let out = []
  self.receive(data, out) catch {
    e => {
      self.receive_error = Some(e)
      self.abort()
      if out.is_empty() {
        raise e
      }
    }
  }
  out
}

///|
/// Close at EOF and reject missing terminal replies and incomplete frames.
pub fn Client::finish(self : Client) -> Unit raise ProtocolError {
  self.check_error()
  self.closed = true
  errdefer self.abort()
  self.decoder.finish()
  if self.pending() != 0 {
    raise ProtocolError("missing final reply")
  }
}
