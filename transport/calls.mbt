///|
/// The metadata returned by org.varlink.service.GetInfo.
#derive(FromJson)
pub struct ServiceInfo {
  vendor : String
  product : String
  version : String
  url : String
  interfaces : Array[String]
}

///|
/// Reject invalid budgets locally. A timeout after enqueueing aborts the peer.
#derive(Debug)
pub suberror CallError {
  InvalidTimeout(Int32)
}

///|
/// Reserve both directions for an entire call, including all callbacks.
/// Validation happens before the transport is touched, so a local input error
/// can be corrected without abandoning this peer.
async fn[T] Peer::exchange(
  self : Peer,
  request : @varlink.Call,
  consume : async () -> T,
  timeout_ms? : Int32,
) -> T {
  self.exchange_batch([request], consume, timeout_ms?)
}

///|
async fn[T] Peer::exchange_batch(
  self : Peer,
  requests : Array[@varlink.Call],
  consume : async () -> T,
  timeout_ms? : Int32,
) -> T {
  if self.sending || self.reading || self.client.pending() != 0 {
    raise BusyPeer
  }
  if timeout_ms is Some(ms) && ms <= 0 {
    raise InvalidTimeout(ms)
  }
  self.sending = true
  self.reading = true
  defer {
    self.reading = false
    self.sending = false
  }
  let packets = self.client.send_batch(requests)
  errdefer self.client.abort()
  async fn run() -> T {
    if packets.is_empty() {
      return consume()
    }
    self.writer.write(packets[0])
    if packets.length() == 1 {
      return consume()
    }
    // A server may have to flush the first reply before reading the next
    // request. Drain both directions and join the writer even for oneway.
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        for i in 1..<packets.length() {
          self.writer.write(packets[i])
        }
      })
      consume()
    })
  }
  match timeout_ms {
    Some(ms) => @async.with_timeout(ms, run)
    None => run()
  }
}

///|
/// Send an ordered batch on an idle peer. Await the callback once for every
/// reply, including errors and terminal frames, with the original zero-based
/// call index. Oneway calls have no callback. The budget covers the whole batch.
/// A successful final upgrade leaves any already-read bytes in client.tail.
pub async fn Peer::pipeline(
  self : Peer,
  calls : Array[@varlink.Call],
  on_reply : async (Int32, @varlink.Delivery) -> Unit,
  timeout_ms? : Int32,
) -> Unit {
  // Snapshot the positions before the first suspension. The caller may mutate
  // the source array while a callback is running.
  let slots = []
  for i, c in calls {
    if !c.oneway {
      slots.push(i)
    }
  }
  self.exchange_batch(
    calls,
    () => {
      let mut next = 0
      while next < slots.length() {
        for delivery in self.read_batch() {
          on_reply(slots[next], delivery)
          if !delivery.response.continues {
            next += 1
          }
        }
        // A malformed suffix may have closed the client after the last slot.
        self.client.check_error()
      }
    },
    timeout_ms?,
  )
}

///|
/// Send one ordinary request on an idle peer. Remote errors are returned as
/// terminal replies. The optional deadline covers the write and the reply.
pub async fn Peer::request(
  self : Peer,
  target : String,
  parameters~ : Json = Json::empty_object(),
  timeout_ms? : Int32,
) -> @varlink.Reply {
  self.exchange(
    @varlink.call(target, parameters~),
    () => {
      guard self.read_batch() is [delivery] else {
        fail("expected a single reply")
      }
      delivery.response
    },
    timeout_ms?,
  )
}

///|
/// Write a oneway call on an idle peer without reading an acknowledgement.
pub async fn Peer::notify(
  self : Peer,
  target : String,
  parameters~ : Json = Json::empty_object(),
  timeout_ms? : Int32,
) -> Unit {
  self.exchange(
    @varlink.call(target, parameters~, oneway=true),
    () => (),
    timeout_ms?,
  )
}

///|
/// Await each nonterminal reply in order, then return the terminal reply once.
/// The time budget includes all batches and callback time. A callback failure
/// aborts the peer, preventing later calls from consuming abandoned replies.
pub async fn Peer::stream(
  self : Peer,
  target : String,
  on_item : async (@varlink.Reply) -> Unit,
  parameters~ : Json = Json::empty_object(),
  timeout_ms? : Int32,
) -> @varlink.Reply {
  self.exchange(
    @varlink.call(target, parameters~, more=true),
    () => {
      for ;; {
        for delivery in self.read_batch() {
          if !delivery.response.continues {
            return delivery.response
          }
          on_item(delivery.response)
        }
      }
    },
    timeout_ms?,
  )
}

///|
/// Read service metadata. A standard remote fault raises RemoteFailure.
pub async fn Peer::get_info(self : Peer, timeout_ms? : Int32) -> ServiceInfo {
  let response = self.request("org.varlink.service.GetInfo", timeout_ms?)
  if response.error is Some(name) {
    raise RemoteFailure(name, response.parameters)
  }
  @json.from_json(response.parameters)
}
