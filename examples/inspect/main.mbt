///|
async fn main {
  guard @env.args().get(1) is Some(path) else { fail("supply a .varlink file") }
  let schema = @varlink.parse(@fs.read_file(path).text())
  println(schema.name)
  for name, decl in schema.members {
    let keyword = match decl {
      Type(_) => "type"
      Method(_, _) => "method"
      Fault(_) => "error"
    }
    println("  \{keyword} \{name}")
  }
}
