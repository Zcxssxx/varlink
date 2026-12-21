///|
fn single(r : @varlink.Reply) -> () -> @varlink.Reply {
  () => r
}

///|
fn mismatch(want : Json, got : Json) -> @varlink.Reply {
  @varlink.reply(error=prefix + "CertificationError", parameters={
    "wants": want,
    "got": got,
  })
}

///|
/// Build a certification service with independent step tracking for each client ID.
pub fn service() -> @varlink.Service raise {
  let svc = @varlink.Service::new(
    vendor="Zcxssxx",
    product="Varlink certification",
    version="0.1.0",
    url="https://github.com/Zcxssxx/varlink",
  )
  svc.register(@varlink.parse(contract))
  let sessions : Map[String, Int32] = Map([])
  let mut serial = 0
  svc.bind(prefix + "Start", _ => {
    serial += 1
    let id = "session-\{serial}"
    sessions[id] = 1
    @varlink.reply(parameters={ "client_id": Json::string(id) })
  })
  for step in 1..<=12 {
    let target = prefix + stage(step)
    svc.stream(target, c => {
      guard c.parameters is Object(p) &&
        p.get("client_id") is Some(String(id)) &&
        sessions.get(id) is Some(expected) else {
        return single(@varlink.reply(error=prefix + "ClientIdError"))
      }
      let data = p.copy()
      data.remove("client_id")
      if expected != step ||
        !matches(step - 1, Json::object(data)) ||
        c.more != (step == 10) ||
        c.oneway != (step == 11) {
        sessions.remove(id)
        return single(
          mismatch(
            {
              "method": Json::string(prefix + stage(expected)),
              "parameters": vector(expected - 1),
            },
            { "method": Json::string(target), "parameters": c.parameters },
          ),
        )
      }
      if step == 12 {
        sessions.remove(id)
      } else {
        sessions[id] = step + 1
      }
      if step == 10 {
        let mut n = 0
        return () => {
          n += 1
          @varlink.reply(
            parameters={ "string": Json::string(line(n)) },
            continues=n < 10,
          )
        }
      }
      single(@varlink.reply(parameters=vector(step)))
    })
  }
  svc
}
