///|
/// Progress through one certification exchange, including all ten Test10 items.
pub struct Session {
  priv mut id : String
  priv mut step : Int32
  priv lines : Array[Json]
}

///|
/// Initialize a session expecting the result of Start.
pub fn Session::new() -> Session {
  { id: "", step: 0, lines: [], }
}

///|
/// Build the initial certification call.
pub fn start() -> @varlink.Call {
  @varlink.call(prefix + "Start")
}

///|
/// Advance from the actual received payload. Test11 and End share a pipeline.
pub fn Session::advance(
  self : Session,
  delivery : @varlink.Delivery,
) -> Array[@varlink.Call] raise {
  let n = self.step
  let r = delivery.response
  guard n <= 12 &&
    delivery.target == prefix + stage(n) &&
    r.error == None &&
    r.parameters is Object(obj) else {
    fail(
      "unexpected certification reply for \{delivery.target}: \{r.error.unwrap_or("invalid response")}",
    )
  }
  let data = obj.copy()
  if n == 0 {
    guard obj.get("client_id") is Some(String(id)) else {
      fail("missing client id")
    }
    self.id = id
  } else if n == 10 {
    let seq = self.lines.length() + 1
    guard obj.get("string") is Some(String(s)) &&
      s == line(seq) &&
      r.continues == (seq < 10) else {
      fail("bad stream item \{seq}")
    }
    self.lines.push(Json::string(s))
    if r.continues {
      return []
    }
    self.step = 12
    let id = Json::string(self.id)
    return [
      @varlink.call(
        prefix + "Test11",
        parameters={
          "client_id": id,
          "last_more_replies": Json::array(self.lines),
        },
        oneway=true,
      ),
      @varlink.call(prefix + "End", parameters={ "client_id": id }),
    ]
  } else if !matches(n, r.parameters) {
    fail("unexpected value from " + stage(n))
  }
  self.step += 1
  if n == 12 {
    return []
  }
  data["client_id"] = Json::string(self.id)
  [
    @varlink.call(
      prefix + stage(self.step),
      parameters=Json::object(data),
      more=self.step == 10,
    ),
  ]
}

///|
/// True after receiving and validating the successful End reply.
pub fn Session::passed(self : Session) -> Bool {
  self.step == 13
}
