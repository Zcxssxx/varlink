///|
fn integral(n : Double, repr : String?) -> Bool {
  if n.is_inf() || n.trunc() != n {
    return false
  }
  // Compare the decimal spelling before rounding at the signed 64-bit boundary.
  if repr is Some(raw) {
    if raw.contains_any(chars=".Ee") {
      return false
    }
    let neg = raw.has_prefix("-")
    let limit = if neg { "-9223372036854775808" } else { "9223372036854775807" }
    return raw.length() < limit.length() ||
      (raw.length() == limit.length() && raw <= limit)
  }
  n >= -9223372036854775808.0 && n < 9223372036854775808.0
}

///|
/// Return the first offending path, or None for a conforming JSON value.
pub fn Interface::invalid(
  self : Interface,
  shape : Shape,
  value : Json,
  path~ : String = "",
) -> String? {
  let bad = Some(if path == "" { "parameters" } else { path })
  match (shape, value) {
    (Nullable(_), Null) => None
    (Nullable(inner), _) => self.invalid(inner, value, path~)
    (_, Null) => bad
    (Anything, _)
    | (Boolean, True | False)
    | (Text, String(_))
    | (Foreign, Object(_)) => None
    (Integer, Number(n, repr~)) if integral(n, repr) => None
    (Floating, Number(n, ..)) if !n.is_inf() && !n.is_nan() => None
    (Choice(tags), String(tag)) if tags.contains(tag) => None
    (Sequence(inner), Array(items)) => {
      for index, item in items {
        if self.invalid(inner, item, path="\{path}[\{index}]") is Some(p) {
          return Some(p)
        }
      }
      None
    }
    (Dictionary(inner), Object(items)) => {
      for key, item in items {
        if self.invalid(inner, item, path="\{path}[\{key}]") is Some(p) {
          return Some(p)
        }
      }
      None
    }
    (Record(fields), Object(items)) => {
      let prefix = if path == "" { "" } else { path + "." }
      for key, field in fields {
        match items.get(key) {
          None if field is Nullable(_) => ()
          None => return Some(prefix + key)
          Some(item) =>
            if self.invalid(field, item, path=prefix + key) is Some(p) {
              return Some(p)
            }
        }
      }
      for key in items.keys() {
        if !fields.contains(key) {
          return Some(prefix + key)
        }
      }
      None
    }
    (Named(key), _) =>
      match self.members.get(key) {
        Some(Type(inner)) => self.invalid(inner, value, path~)
        _ => bad
      }
    _ => bad
  }
}
