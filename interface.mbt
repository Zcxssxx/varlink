///|
/// A resolved type expression. Named references are looked up in their declaring interface.
pub(all) enum Shape {
  Boolean
  Integer
  Floating
  Text
  Foreign
  Anything
  Record(Map[String, Shape])
  Choice(Array[String])
  Sequence(Shape)
  Dictionary(Shape)
  Nullable(Shape)
  Named(String)
}

///|
/// A shared namespace of type definitions, method signatures and error payloads.
pub(all) enum Member {
  Type(Shape)
  Method(Shape, Shape)
  Fault(Shape)
}

///|
/// A parsed contract with source text and documentation. Treat its member maps as read-only.
pub struct Interface {
  name : String
  source : String
  description : String
  docs : Map[String, String]
  members : Map[String, Member]
}

///|
/// The one-based source line and explanation of a rejected declaration.
#derive(Debug)
pub suberror DefinitionError {
  InvalidDefinition(Int32, String)
}

///|
fn alpha(c : Char) -> Bool {
  (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')
}

///|
fn digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
/// Check a reverse-domain interface name, including digits and internal hyphens.
pub fn valid_interface(s : String) -> Bool {
  let mut first = true
  let mut dots = 0
  let mut dash = false
  for c in s {
    if c == '.' {
      if first || dash {
        return false
      }
      first = true
      dots += 1
    } else {
      if first && !alpha(c) && !(dots > 0 && digit(c)) {
        return false
      }
      dash = c == '-'
      if !dash && !alpha(c) && !digit(c) {
        return false
      }
      first = false
    }
  }
  dots > 0 && !first && !dash
}

///|
fn identifier(s : String, decl~ : Bool) -> Bool {
  let mut start = true
  let mut underscore = false
  for c in s {
    if start {
      if !alpha(c) || (decl && c > 'Z') {
        return false
      }
      start = false
    } else if c == '_' && !decl && !underscore {
      underscore = true
    } else if alpha(c) || digit(c) {
      underscore = false
    } else {
      return false
    }
  }
  !start && !underscore
}

///|
priv struct Token {
  word : String
  doc : String
  line : Int32
}

///|
priv struct Parser {
  tokens : Array[Token]
  mut pos : Int32
  refs : Array[Token]
}

///|
fn space(c : Char) -> Bool {
  match c {
    ' '
    | '\t'
    | '\u{00A0}'
    | '\u{FEFF}'
    | '\u{1680}'
    | '\u{180E}'
    | '\u{202F}'
    | '\u{205F}'
    | '\u{3000}' => true
    _ => c >= '\u{2000}' && c <= '\u{200a}'
  }
}

///|
fn newline(c : Char) -> Bool {
  c == '\n' || c == '\r' || c == '\u{2028}' || c == '\u{2029}'
}

///|
fn tokenize(source : String) -> Parser {
  let a = source.to_array()
  let tokens = []
  let mut line = 1
  let mut i = 0
  let comments : Array[String] = []
  let mut clean = true
  let mut comment = false
  while i < a.length() {
    let c = a[i]
    i += 1
    if newline(c) {
      if c == '\r' && a.get(i) == Some('\n') {
        i += 1
      }
      if !comment {
        comments.clear()
      }
      line += 1
      clean = true
      comment = false
    } else if c == '#' {
      if a.get(i) == Some(' ') {
        i += 1
      }
      let start = i
      while i < a.length() && !newline(a[i]) {
        i += 1
      }
      if clean {
        comments.push(String::from_array(a[start:i]) + "\n")
        comment = true
      }
    } else if !space(c) {
      let start = i - 1
      if c == '-' && a.get(i) == Some('>') {
        i += 1
      } else if c == '[' {
        // Recognize the whole prefix before skipping whitespace or comments.
        // A bare '[' stays an invalid token at the original source line.
        if a.get(i) == Some(']') {
          i += 1
        } else if i + 7 <= a.length() &&
          String::from_array(a[i:i + 7]) == "string]" {
          i += 7
        }
      } else if alpha(c) || digit(c) || c == '_' || c == '.' || c == '-' {
        while i < a.length() {
          let x = a[i]
          if !(alpha(x) || digit(x) || x == '_' || x == '.' || x == '-') {
            break
          }
          i += 1
        }
      }
      tokens.push(Token::{
        word: String::from_array(a[start:i]),
        line,
        doc: comments.join(""),
      })
      comments.clear()
      clean = false
    }
  }
  tokens.push({ word: "", line, doc: "", })
  { tokens, pos: 0, refs: [], }
}

///|
fn Parser::peek(self : Parser) -> Token {
  self.tokens[self.pos]
}

///|
fn Parser::eat(self : Parser, word : String) -> Bool {
  if self.peek().word != word {
    return false
  }
  self.pos += 1
  true
}

///|
fn Parser::expect(self : Parser, word : String) -> Unit raise DefinitionError {
  if !self.eat(word) {
    raise InvalidDefinition(self.peek().line, "expected " + word)
  }
}

///|
fn Parser::name(self : Parser, decl~ : Bool) -> String raise DefinitionError {
  let t = self.peek()
  if !identifier(t.word, decl~) {
    raise InvalidDefinition(t.line, "invalid name: " + t.word)
  }
  self.pos += 1
  t.word
}

///|
priv enum Layer {
  Optional
  Items
  Values
  Field(Map[String, Shape], String)
}

///|
fn Parser::begin_field(
  self : Parser,
  fields : Map[String, Shape],
  stack : Array[Layer],
) -> Unit raise DefinitionError {
  let t = self.peek()
  let key = self.name(decl=false)
  if fields.contains(key) {
    raise InvalidDefinition(t.line, "duplicate field " + key)
  }
  self.expect(":")
  stack.push(Field(fields, key))
}

///|
/// A nonempty record needs a field type before it can be completed.
/// Empty records and enums can be returned immediately.
fn Parser::open_group(
  self : Parser,
  stack : Array[Layer],
  allow_enum~ : Bool,
) -> Shape? raise DefinitionError {
  self.expect("(")
  if self.eat(")") {
    return Some(Record(Map([])))
  }
  if allow_enum &&
    self.peek().word != "" &&
    self.tokens[self.pos + 1].word != ":" {
    let tags = Map([])
    for ;; {
      let t = self.peek()
      let name = self.name(decl=false)
      if tags.contains(name) {
        raise InvalidDefinition(t.line, "duplicate tag " + name)
      }
      tags[name] = ()
      if !self.eat(",") {
        break
      }
    }
    self.expect(")")
    return Some(Choice(tags.keys().to_array()))
  }
  self.begin_field(Map([]), stack)
  None
}

///|
/// Keep unfinished records and container prefixes on an explicit stack.
/// Remote descriptions can nest both without consuming the host call stack.
fn Parser::group(
  self : Parser,
  allow_enum~ : Bool,
) -> Shape raise DefinitionError {
  let stack = []
  let mut result = self.open_group(stack, allow_enum~)
  for ;; {
    if result is Some(value) {
      guard stack.pop() is Some(layer) else { return value }
      result = match layer {
        Optional => Some(Nullable(value))
        Items => Some(Sequence(value))
        Values => Some(Dictionary(value))
        Field(fields, key) => {
          fields[key] = value
          if self.eat(",") {
            self.begin_field(fields, stack)
            None
          } else {
            self.expect(")")
            Some(Record(fields))
          }
        }
      }
    } else if self.eat("?") {
      if self.peek().word == "?" {
        raise InvalidDefinition(self.peek().line, "duplicate ?")
      }
      stack.push(Optional)
    } else if self.eat("[]") {
      stack.push(Items)
    } else if self.eat("[string]") {
      stack.push(Values)
    } else if self.peek().word == "(" {
      result = self.open_group(stack, allow_enum=true)
    } else {
      result = Some(self.atom())
    }
  }
}

///|
fn Parser::atom(self : Parser) -> Shape raise DefinitionError {
  let t = self.peek()
  self.pos += 1
  match t.word {
    "bool" => Boolean
    "int" => Integer
    "float" => Floating
    "string" => Text
    "object" => Foreign
    "any" => Anything
    s if identifier(s, decl=true) => {
      self.refs.push(t)
      Named(s)
    }
    _ => raise InvalidDefinition(t.line, "expected a type")
  }
}

///|
/// Parse one interface, resolving all references after the last declaration.
pub fn parse(source : String) -> Interface raise DefinitionError {
  let p = tokenize(source)
  let description = p.peek().doc
  p.expect("interface")
  let name = p.peek().word
  if !valid_interface(name) {
    raise InvalidDefinition(p.peek().line, "invalid interface " + name)
  }
  p.pos += 1
  let members : Map[String, Member] = Map([])
  let docs = Map([])
  while p.peek().word != "" {
    let t = p.peek()
    p.pos += 1
    let key = p.name(decl=true)
    if members.contains(key) {
      raise InvalidDefinition(t.line, "duplicate decl " + key)
    }
    if t.doc != "" {
      docs[key] = t.doc
    }
    members[key] = match t.word {
      "type" => Type(p.group(allow_enum=true))
      "error" => Fault(p.group(allow_enum=false))
      "method" => {
        let input = p.group(allow_enum=false)
        p.expect("->")
        Method(input, p.group(allow_enum=false))
      }
      _ => raise InvalidDefinition(t.line, "unknown declaration " + t.word)
    }
  }
  for reference in p.refs {
    if !(members.get(reference.word) is Some(Type(_))) {
      raise InvalidDefinition(
        reference.line,
        "undefined type " + reference.word,
      )
    }
  }
  { name, source, description, docs, members, }
}
