///|
/// Wire contract for the Varlink language-binding certification exchange.
pub let contract : String =
  #|interface org.varlink.certification
  #|type Interface (foo: ?[]?[string](foo, bar, baz), anon: (foo: bool, bar: bool))
  #|type MyType (
  #|  object: object, enum: (one, two, three), struct: (first: int, second: string),
  #|  array: []string, dictionary: [string]string, stringset: [string](),
  #|  nullable: ?string, nullable_array_struct: ?[](first: int, second: string),
  #|  interface: Interface
  #|)
  #|method Start() -> (client_id: string)
  #|method Test01(client_id: string) -> (bool: bool)
  #|method Test02(client_id: string, bool: bool) -> (int: int)
  #|method Test03(client_id: string, int: int) -> (float: float)
  #|method Test04(client_id: string, float: float) -> (string: string)
  #|method Test05(client_id: string, string: string) -> (bool: bool, int: int, float: float, string: string)
  #|method Test06(client_id: string, bool: bool, int: int, float: float, string: string) -> (struct: (bool: bool, int: int, float: float, string: string))
  #|method Test07(client_id: string, struct: (bool: bool, int: int, float: float, string: string)) -> (map: [string]string)
  #|method Test08(client_id: string, map: [string]string) -> (set: [string]())
  #|method Test09(client_id: string, set: [string]()) -> (mytype: MyType)
  #|method Test10(client_id: string, mytype: MyType) -> (string: string)
  #|method Test11(client_id: string, last_more_replies: []string) -> ()
  #|method End(client_id: string) -> (all_ok: bool)
  #|error ClientIdError()
  #|error CertificationError(wants: object, got: object)

///|
let prefix = "org.varlink.certification."

///|
fn stage(i : Int32) -> String {
  match i {
    0 => "Start"
    12 => "End"
    n if n < 10 => "Test0\{n}"
    n => "Test\{n}"
  }
}

///|
fn line(i : Int32) -> String {
  "Reply number \{i}"
}

///|
fn record() -> Json {
  {
    "bool": false,
    "int": 2,
    "float": 3.141592653589793,
    "string": "a lot of string",
  }
}

///|
fn vector(i : Int32) -> Json {
  let dict : Json = { "foo": "Foo", "bar": "Bar" }
  let keys : Json = { "one": {}, "two": {}, "three": {} }
  match i {
    1 => { "bool": true }
    2 => { "int": 1 }
    3 => { "float": 1.0 }
    4 => { "string": "ping" }
    5 => record()
    6 => { "struct": record() }
    7 => { "map": dict }
    8 => { "set": keys }
    9 =>
      {
        "mytype": {
          "object": {
            "method": "org.varlink.certification.Test09",
            "parameters": { "map": dict },
          },
          "enum": "two",
          "struct": { "first": 1, "second": "2" },
          "array": ["one", "two", "three"],
          "dictionary": dict,
          "stringset": keys,
          "nullable": null,
          "nullable_array_struct": null,
          "interface": {
            "foo": [
              null,
              { "foo": "foo", "bar": "bar" },
              null,
              { "one": "foo", "two": "bar" },
            ],
            "anon": { "foo": true, "bar": false },
          },
        },
      }
    10 =>
      {
        "last_more_replies": Json::array(
          Array::makei(10, n => Json::string(line(n + 1))),
        ),
      }
    12 => { "all_ok": true }
    _ => Json::empty_object()
  }
}

// Test09 may omit either optional field or send explicit null. Never mutate the payload.

///|
fn matches(i : Int32, value : Json) -> Bool {
  if i == 9 &&
    value is Object(obj) &&
    obj.length() == 1 &&
    obj.get("mytype") is Some(Object(data)) {
    let copy = data.copy()
    for k in ["nullable", "nullable_array_struct"] {
      if !copy.contains(k) {
        copy[k] = null
      }
    }
    return vector(i) == { "mytype": Json::object(copy) }
  }
  vector(i) == value
}
