///|
fn broken(f : () -> Unit raise ProtocolError) -> Unit raise {
  let caught = try {
    f()
    false
  } catch {
    ProtocolError(_) => true
  }
  assert_true(caught)
}

///|
test "all byte splits including UTF-8, embedded escaped NUL and adjacent frames" {
  let params : Json = {
    "s": "界\u{0}🚀",
    "items": [null, { "a": {} }],
    "n": null,
  }
  let packet = call("a.b.Run", parameters=params, more=true, extensions={
      "vendor.test": { "v": 1 },
    }).encode() +
    reply(parameters=params).encode()
  for i in 0..<=packet.length() {
    let stream = Framer::new()
    let values = stream.feed(packet[:i]) + stream.feed(packet[i:])
    stream.finish()
    assert_eq(values.length(), 2)
    let c = Call::decode(values[0])
    assert_true(c.more && c.extensions.contains("vendor.test"))
    assert_true(
      c.parameters == params && Reply::decode(values[1]).parameters == params,
    )
  }
}

///|
test "malformed frames and incomplete EOF poison the stream" {
  for
    b in [
      b"not-json\x00", b"\x00", b"\"\xff\"\x00", b"{\"x\":0,\"x\":1}\x00", b"{}",
    ] {
    let d = Framer::new()
    broken(fn() {
      ignore(d.feed(b))
      d.finish()
    })
    broken(fn() { ignore(d.feed(b"{}\x00")) })
  }
  broken(fn() { ignore(Framer::new(limit=1).feed(b"{}\x00")) })
}

///|
test "envelopes, invalid flags and optional nulls" {
  for
    b in (
      [
        {},
        { "method": 1 },
        { "method": "Run" },
        { "method": "a.b.X", "more": "yes" },
        { "method": "a.b.X", "bad": {} },
      ] : Array[Json]) {
    broken(fn() { ignore(Call::decode(b)) })
  }
  broken(fn() {
    ignore(Reply::decode({ "error": "a.b.Err", "continues": true }))
  })
  broken(fn() { ignore(Reply::decode({ "parameters": [] })) })
  broken(fn() { ignore(call("a.b.X", more=true, oneway=true).encode()) })
  let c = Call::decode({ "method": "a.b.X", "parameters": null, "more": null })
  assert_true(!c.more && c.parameters == Json::null())
  assert_true(!Reply::decode({ "continues": false }).continues)
}

///|
test "signed integer JSON spelling survives the wire" {
  let i = parse("interface a.b")
  for n in ["9223372036854775807", "-9223372036854775808"] {
    let v = Framer::new().feed(@utf8.encode(n + "\u{0}"))[0]
    assert_eq(v.stringify(), n)
    assert_eq(i.invalid(Integer, v), None)
  }
  for n in ["9223372036854775808", "-9223372036854775809"] {
    assert_true(
      i.invalid(Integer, @json.parse(n, preserve_number_repr=true)) is Some(_),
    )
  }
}
