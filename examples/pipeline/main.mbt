///|
let protocol =
  #|interface org.example.counter
  #|# Reset without waiting for acknowledgement.
  #|method Reset() -> ()
  #|method Count() -> (value: int)
  #|method Read() -> (value: int)

///|
fn main {
  let svc = @varlink.Service::new(
    vendor="Example",
    product="Counter",
    version="1",
    url="https://example.org",
  )
  svc.register(@varlink.parse(protocol))
  let mut value = 8
  let current = () => Json::object({ "value": Json::number(value.to_double()) })
  svc.bind("org.example.counter.Reset", _ => {
    value = 0
    @varlink.reply()
  })
  svc.stream("org.example.counter.Count", _ => {
    () => {
      value += 1
      @varlink.reply(parameters=current(), continues=value < 3)
    }
  })
  svc.bind("org.example.counter.Read", _ => @varlink.reply(parameters=current()))
  let client = @varlink.Client::checked([@varlink.parse(protocol)])
  let server = @varlink.Server::new(svc)
  let frames = client.send_batch([
    @varlink.call("org.example.counter.Reset", oneway=true),
    @varlink.call("org.example.counter.Count", more=true),
    @varlink.call("org.example.counter.Read"),
  ])
  server.feed(frames[0] + frames[1] + frames[2])
  while server.next() is Some(data) {
    for d in client.feed(data) {
      println(
        "\{d.target} \{d.response.parameters.stringify()} continues=\{d.response.continues}",
      )
    }
    client.check_error()
  }
  client.finish()
  server.finish()
}
