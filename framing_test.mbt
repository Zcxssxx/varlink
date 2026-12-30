///|
test "public framer rejects input after EOF or failure even for empty chunks" {
  for clean in [true, false] {
    let decoder : @varlink.Framer = @varlink.Framer::new(limit=2)
    assert_true(decoder.feed(b"").is_empty())
    assert_eq(decoder.feed(b"{}\x00{}\x00").length(), 2)
    if clean {
      decoder.finish()
    } else {
      let too_large = try {
        ignore(decoder.feed(b"123"))
        false
      } catch {
        @varlink.ProtocolError(reason) => reason == "frame too large"
      }
      assert_true(too_large)
    }
    for data in [b"", b"{}\x00"] {
      let closed = try {
        ignore(decoder.feed(data))
        false
      } catch {
        @varlink.ProtocolError(reason) => reason == "closed stream"
      }
      assert_true(closed)
    }
  }
}
