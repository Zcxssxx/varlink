///|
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
pub(all) enum Member {
  Type(Shape)
  Method(Shape, Shape)
  Fault(Shape)
}

///|
pub struct Interface {
  name : String
  source : String
  description : String
  docs : Map[String, String]
  members : Map[String, Member]
}

///|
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
  let mut doc = ""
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
        doc = ""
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
        doc += String::from_array(a[start:i]) + "\n"
        comment = true
      }
    } else if !space(c) {
      let start = i - 1
      if c == '-' && a.get(i) == Some('>') {
        i += 1
      } else if alpha(c) || digit(c) || c == '_' || c == '.' || c == '-' {
        while i < a.length() {
          let x = a[i]
          if !(alpha(x) || digit(x) || x == '_' || x == '.' || x == '-') {
            break
          }
          i += 1
        }
      }
      tokens.push(Token::{ word: String::from_array(a[start:i]), line, doc, })
      doc = ""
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
fn Parser::group(
  self : Parser,
  allow_enum~ : Bool,
) -> Shape raise DefinitionError {
  self.expect("(")
  let fields = Map([])
  if self.eat(")") {
    return Record(fields)
  }
  let first = self.name(decl=false)
  if allow_enum && self.peek().word != ":" {
    let tags = [first]
    while self.eat(",") {
      let t = self.peek()
      let tag = self.name(decl=false)
      if tags.contains(tag) {
        raise InvalidDefinition(t.line, "duplicate tag " + tag)
      }
      tags.push(tag)
    }
    self.expect(")")
    return Choice(tags)
  }
  self.expect(":")
  fields[first] = self.shape()
  while self.eat(",") {
    let t = self.peek()
    let key = self.name(decl=false)
    if fields.contains(key) {
      raise InvalidDefinition(t.line, "duplicate field " + key)
    }
    self.expect(":")
    fields[key] = self.shape()
  }
  self.expect(")")
  Record(fields)
}

///|
fn Parser::shape(self : Parser) -> Shape raise DefinitionError {
  if self.eat("?") {
    if self.peek().word == "?" {
      raise InvalidDefinition(self.peek().line, "duplicate ?")
    }
    return Nullable(self.shape())
  }
  if self.eat("[") {
    if self.eat("]") {
      return Sequence(self.shape())
    }
    self.expect("string")
    self.expect("]")
    return Dictionary(self.shape())
  }
  let t = self.peek()
  if t.word == "(" {
    return self.group(allow_enum=true)
  }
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
