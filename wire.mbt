///|
/// Invalid framing, message fields or connection state.
#derive(Debug)
pub suberror ProtocolError {
  ProtocolError(String)
}

///|
/// A fully qualified method call. The target field maps to the JSON method property.
pub struct Call {
  target : String
  parameters : Json
  oneway : Bool
  more : Bool
  upgrade : Bool
  extensions : Map[String, Json]
}

///|
/// A successful result or a terminal error with optional parameters.
pub struct Reply {
  parameters : Json
  continues : Bool
  error : String?
  extensions : Map[String, Json]
}

///|
/// Construct a call. Encoding validates the target, parameter envelope and flag combinations.
pub fn call(
  target : String,
  parameters~ : Json = Json::empty_object(),
  oneway~ : Bool = false,
  more~ : Bool = false,
  upgrade~ : Bool = false,
  extensions~ : Map[String, Json] = Map([]),
) -> Call {
  { target, parameters, oneway, more, upgrade, extensions, }
}

///|
/// Construct a reply. A terminal error cannot request another reply.
pub fn reply(
  parameters~ : Json = Json::empty_object(),
  continues~ : Bool = false,
  error? : String,
  extensions~ : Map[String, Json] = Map([]),
) -> Reply {
  { parameters, continues, error, extensions, }
}

///|
fn qualified(name : String) -> (String, String) raise ProtocolError {
  guard name.rev_find(".") is Some(i) else {
    raise ProtocolError("unqualified name")
  }
  let domain = name[:i].to_owned()
  let short = name[i + 1:].to_owned()
  if !valid_interface(domain) || !identifier(short, decl=true) {
    raise ProtocolError("invalid name: " + name)
  }
  (domain, short)
}

///|
fn flag(obj : Map[String, Json], key : String) -> Bool raise ProtocolError {
  match obj.get(key) {
    None | Some(Null | False) => false
    Some(True) => true
    _ => raise ProtocolError("expected boolean " + key)
  }
}

///|
fn extensions(
  obj : Map[String, Json],
  known : Array[String],
) -> Map[String, Json] raise ProtocolError {
  let extra = Map([])
  for k, v in obj {
    if known.contains(k) {
      continue
    }
    if !valid_interface(k) || !(v is Object(_)) {
      raise ProtocolError("invalid extension " + k)
    }
    extra[k] = v
  }
  extra
}

///|
/// Decode a complete call. A server retains invalid parameter shapes long
/// enough to return InvalidParameter or suppress a oneway error.
pub fn Call::decode(value : Json) -> Call raise ProtocolError {
  let c = decode_request(value)
  c.check()
  c
}

///|
fn decode_request(value : Json) -> Call raise ProtocolError {
  guard value is Object(m) && m.get("method") is Some(String(target)) else {
    raise ProtocolError("missing method")
  }
  ignore(qualified(target))
  let oneway = flag(m, "oneway")
  let more = flag(m, "more")
  let upgrade = flag(m, "upgrade")
  let parameters = m.get("parameters").unwrap_or(Json::empty_object())
  let extra = extensions(m, [
    "method", "parameters", "oneway", "more", "upgrade",
  ])
  { target, parameters, oneway, more, upgrade, extensions: extra, }
}

///|
/// Validate reply fields, including optional nulls and vendor extensions.
pub fn Reply::decode(value : Json) -> Reply raise ProtocolError {
  guard value is Object(m) else { raise ProtocolError("expected reply") }
  let continues = flag(m, "continues")
  let error = match m.get("error") {
    None | Some(Null) => None
    Some(String(e)) => {
      ignore(qualified(e))
      Some(e)
    }
    _ => raise ProtocolError("invalid error")
  }
  if continues && error != None {
    raise ProtocolError("error must terminate stream")
  }
  let parameters = m.get("parameters").unwrap_or(Json::empty_object())
  if !(parameters is (Object(_) | Null)) {
    raise ProtocolError("invalid parameters")
  }
  let extra = extensions(m, ["error", "parameters", "continues"])
  { parameters, continues, error, extensions: extra, }
}

///|
fn envelope(
  extra : Map[String, Json],
  parameters : Json,
) -> Map[String, Json] raise ProtocolError {
  let m = extensions(extra, [])
  if !(parameters is Object(o) && o.is_empty()) {
    m["parameters"] = parameters
  }
  m
}

///|
fn Call::conflicting_flags(self : Call) -> Bool {
  (self.oneway && self.more) || (self.upgrade && (self.oneway || self.more))
}

///|
fn Call::check(self : Call) -> Unit raise ProtocolError {
  if !(self.parameters is (Object(_) | Null)) || self.conflicting_flags() {
    raise ProtocolError("invalid call")
  }
}

///|
/// Encode a single call including the NUL delimiter.
pub fn Call::encode(self : Call) -> Bytes raise ProtocolError {
  ignore(qualified(self.target))
  self.check()
  let obj = envelope(self.extensions, self.parameters)
  obj["method"] = Json::string(self.target)
  if self.oneway {
    obj["oneway"] = true
  }
  if self.more {
    obj["more"] = true
  }
  if self.upgrade {
    obj["upgrade"] = true
  }
  frame(Json::object(obj))
}

///|
/// Encode one validated reply with its NUL delimiter.
pub fn Reply::encode(self : Reply) -> Bytes raise ProtocolError {
  let obj = envelope(self.extensions, self.parameters)
  if self.error is Some(e) {
    obj["error"] = Json::string(e)
  }
  if self.continues {
    obj["continues"] = true
  }
  let v = Json::object(obj)
  ignore(Reply::decode(v))
  frame(v)
}

///|
/// Serialize a JSON value to UTF-8 and append one NUL. Use Call or Reply for envelope checks.
pub fn frame(value : Json) -> Bytes {
  @utf8.encode(value.stringify()) + b"\x00"
}

///|
/// Incremental decoder for one direction of a byte stream.
struct Framer {
  pending : Array[Byte]
  limit : Int32
  mut closed : Bool
}

///|
/// Set the maximum byte count of each incoming JSON payload, excluding the delimiter.
pub fn Framer::new(limit~ : Int32 = 16777216) -> Framer {
  { pending: [], limit, closed: false, }
}

///|
fn Framer::push(self : Framer, byte : Byte) -> Json? raise ProtocolError {
  if self.closed {
    raise ProtocolError("closed stream")
  }
  if byte != 0 {
    if self.pending.length() >= self.limit {
      self.closed = true
      raise ProtocolError("frame too large")
    }
    self.pending.push(byte)
    return None
  }
  let data = Bytes::from_array(self.pending)
  self.pending.clear()
  let msg = @json.parse(
    @utf8.decode(data),
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    _ => {
      self.closed = true
      raise ProtocolError("invalid UTF-8 or JSON")
    }
  }
  Some(msg)
}

///|
/// Consume a chunk and return complete frames in wire order. After EOF or
/// failure, every feed raises ProtocolError, including an empty chunk.
pub fn Framer::feed(
  self : Framer,
  bytes : BytesView,
) -> Array[Json] raise ProtocolError {
  if self.closed {
    raise ProtocolError("closed stream")
  }
  let frames = []
  for b in bytes {
    if self.push(b) is Some(v) {
      frames.push(v)
    }
  }
  frames
}

///|
/// Signal EOF and reject a partial final frame.
pub fn Framer::finish(self : Framer) -> Unit raise ProtocolError {
  self.closed = true
  if !self.pending.is_empty() {
    raise ProtocolError("partial frame at EOF")
  }
}
