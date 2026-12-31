# Varlink · MoonBit 接口契约与调用协议

[![Contract and wire](https://github.com/Zcxssxx/varlink/actions/workflows/ci.yml/badge.svg)](https://github.com/Zcxssxx/varlink/actions/workflows/ci.yml)

一份 `.varlink` 定义决定了服务接受什么参数、返回哪些字段、可以发出哪些错误。`Zcxssxx/varlink` 用同一个解析结果执行这三项检查，并通过 `org.varlink.service` 把原始定义交给客户端。

## 0.3.2 · 安装与调用

在现有 MoonBit 项目中运行 `moon add Zcxssxx/varlink@0.3.2`。核心包可用于 Wasm、Wasm GC、JS 和 Native。`Zcxssxx/varlink/transport` 提供原生异步调用。

0.3.2 要求 `[]` 和 `[string]` 内部连续书写。客户端读取到合法回复和后续坏帧时，会先保留所有已经验证的回复，并立即关闭协议状态。手动收发时，处理完每批回复后调用 `client.check_error()`，再决定是否继续读写。见[同一块中出现坏帧](docs/protocol.md#同一块中出现坏帧)。

批量调用会先校验整批请求，再按原始下标处理每一帧回复。例如一次发送单向重置、流式计数和读取，三次计数回复和一次读取回复的下标依次为 `1, 1, 1, 2`。见[批量调用与回调](docs/protocol.md#批量调用与回调)。

| 需要做什么 | 使用哪个接口 |
| --- | --- |
| 读取服务元数据 | `peer.get_info(timeout_ms=5000)` 返回含版本号和接口列表的 `ServiceInfo` |
| 获取并缓存接口定义 | `peer.discover(name, timeout_ms=5000)` |
| 批量发现接口 | `peer.discover_many(names, timeout_ms=5000)` 去重查询并按输入顺序返回契约 |
| 整批校验和编码 | `client.send_batch(calls)` 返回有序的 NUL 帧，适用于四个后端 |
| 在原生连接上执行流水线 | `peer.pipeline(calls, on_reply, timeout_ms=5000)` 按下标交付每一帧，包括终止帧与错误 |
| 发起一次调用 | `peer.request(target, parameters=body)` 返回终止回复 |
| 发送单向通知 | `peer.notify(target, parameters=body)` 写完即返回 |
| 按顺序处理流式回复 | `peer.stream(target, on_item)` 逐条交付中间回复，返回最终回复 |

需要手动安排收发时，仍可使用 `send` 和 `receive`。高层调用需要空闲连接，`pipeline` 会一直占用连接到整批结束。详细语义见[超时与流式回调](docs/protocol.md#超时与流式回调)。

## 从接口读到消息

[目录服务契约](examples/inspect/org.example.catalog.varlink)声明了一个查询方法。`labels` 是字符串集合，`note` 可缺省或显式为 `null`。

```varlink
interface org.example.catalog
type Entry (name: string, labels: [string](), note: ?string, state: (ready, stale))
method Lookup(name: string) -> (entry: Entry)
error Missing(name: string)
```

查询 `manual` 时，连接上的第一帧来自客户端，第二帧来自服务端。每行末尾的 `<NUL>` 代表一个字节 `0x00`，不传输换行符。

```text
{"method":"org.example.catalog.Lookup","parameters":{"name":"manual"}}<NUL>
{"parameters":{"entry":{"name":"manual","labels":{"public":{}},"note":null,"state":"ready"}}}<NUL>
```

如果找不到该条目，服务可将第二帧换成以下错误帧。错误会终结当前调用。

```text
{"error":"org.example.catalog.Missing","parameters":{"name":"manual"}}<NUL>
```

## 在本机运行

使用 [MoonBit 工具链](https://www.moonbitlang.com/download)，编译器版本要求为 `moonc v1.0.0-rc3` 或更高。模块清单位于 [moon.mod](moon.mod)。原生示例还需要可用的 C 工具链。先在准备存放项目的目录中克隆仓库，随后从仓库根目录运行示例。

```sh
git clone https://github.com/Zcxssxx/varlink.git
cd varlink
moon version --all
moon update
```

若 Windows 的 `moon version --all` 显示 `moonc.cmd` 且链接时报命令行过长，可在当前 PowerShell 窗口执行 `$env:MOONC_OVERRIDE = $null`，让工具链直接使用 `moonc.exe`，然后重跑原命令。

### 1 · 读取接口文件

```sh
moon run --target native examples/inspect -- examples/inspect/org.example.catalog.varlink
```

程序对整个文件做语法与引用检查，按声明顺序打印成员。可将路径换成自己的文件。

```text
org.example.catalog
  type Entry
  method Lookup
  error Missing
```

### 2 · 在一条连接上排队三个请求

```sh
moon run examples/pipeline
```

[计数器](examples/pipeline/main.mbt)将 Reset、Count、Read 三帧合并后交给服务端。Reset 使用 `oneway`，所以第一条可见回复属于 Count。第三条计数回复释放连接后，Read 才能读取最终值。

```text
org.example.counter.Count {"value":1} continues=true
org.example.counter.Count {"value":2} continues=true
org.example.counter.Count {"value":3} continues=false
org.example.counter.Read {"value":3} continues=false
```

### 3 · 通过 TCP 运行认证客户端和服务端

在终端 A 启动[原生服务](examples/tcp/main.mbt)，等到显示 `Listening on 127.0.0.1:24816`。服务端使用独立的构建目录，避免 Windows 上的客户端重新链接时覆盖正在运行的 `tcp.exe`。

```sh
moon run --target native --target-dir _build/listener examples/tcp -- server 127.0.0.1:24816
```

在终端 B 进入同一目录并运行客户端。

```sh
moon run --target native examples/tcp -- client 127.0.0.1:24816
```

```text
Test01-Test11 passed | 10 stream replies | End all_ok=true
```

客户端先用 `GetInterfaceDescription` 获取认证契约，确认接口名称后再逐条校验请求与回复。Test10 收集十个字符串，Test11 用 `oneway` 提交列表，End 确认结果。终端 A 可用 Ctrl+C 结束监听。示例只用于本机互通测试。

若端口已占用，把服务端命令中的地址改成 `127.0.0.1:0`，由系统分配空闲端口。客户端使用服务端打印的实际地址。

### 4 · 查询运行中的服务

保持终端 A 的服务端运行。在终端 B 使用 `info` 查询服务端当前版本及已安装的接口。

```sh
moon run --target native examples/tcp -- info 127.0.0.1:24816
```

```text
Zcxssxx / Varlink certification 0.3.2
https://github.com/Zcxssxx/varlink
  org.varlink.service
  org.varlink.certification
```

### 5 · 列出服务的契约目录

保持终端 A 运行，在终端 B 执行以下命令。客户端从 `GetInfo` 获取接口列表，复用内置的标准服务契约，批量加载缺少的定义，再按声明种类统计成员。

```sh
moon run --target native examples/tcp -- catalog 127.0.0.1:24816
```

```text
org.varlink.service methods=2 types=0 errors=6
org.varlink.certification methods=13 types=2 errors=2
```

## 库入口

在 `moon.pkg` 中导入 `"Zcxssxx/varlink"`。根包以字节块为输入与输出，可独立于套接字使用。下面的服务将原样返回可空的消息字段。

```moonbit
fn main {
  let schema = @varlink.parse("interface org.example.echo\nmethod Echo(text:?string)->(text:?string)")
  let svc = @varlink.Service::new(
    vendor="Example", product="Echo", version="1", url="https://example.org",
  )
  svc.register(schema)
  svc.bind("org.example.echo.Echo", c => @varlink.reply(parameters=c.parameters))
  let server = @varlink.Server::new(svc)
  let client = @varlink.Client::checked([schema])
  server.feed(client.send(@varlink.call("org.example.echo.Echo", parameters={"text":null})))
  while server.next() is Some(bytes) {
    for d in client.feed(bytes) {
      println(d.response.parameters.stringify())
    }
    client.check_error()
  }
  client.finish()
  server.finish()
}
```

上例输出 `{"text":null}`。将 `null` 换成整数会在发送前触发 `ProtocolError`，错误信息会指出字段 `text`。需要直接处理未知接口的网关或调试工具仍可使用 `Client::new()`。

### 从运行中的服务读取契约

原生应用在 `moon.pkg` 中同时导入 `"Zcxssxx/varlink/transport"`。已有 TCP 连接 `conn` 时，可以在异步函数内按需加载接口。

```moonbit
let peer = @transport.Peer::checked(conn, conn)
let info = peer.get_info(timeout_ms=5000)
println(info.version)
let schemas = peer.discover_many(info.interfaces, timeout_ms=5000)
for schema in schemas {
  println(schema.name)
}
```

首次发现需要空闲连接。成功后，当前连接会缓存契约。若已持有可信定义，可用 `Peer::checked(conn, conn, interfaces=[schema])` 直接指定。完整调用见 [TCP 客户端](examples/tcp/main.mbt)。

| 从契约到连接 | 入口 | 用途 |
| --- | --- | --- |
| 接口定义 | [interface.mbt](interface.mbt) | `parse` 保留原文、相邻文档注释和成员顺序，解析后统一检查类型引用 |
| 值校验 | [validation.mbt](validation.mbt) | `Interface::invalid` 返回第一个非法字段的路径 |
| 线格式 | [wire.mbt](wire.mbt) | `Framer` 增量解帧，`Call` 与 `Reply` 编解码 |
| 服务分派 | [service.mbt](service.mbt) | `register` 安装接口，`bind` 处理单回复，`stream` 为每次调用创建回复生成器 |
| 连接 | [connection.mbt](connection.mbt) | `Client` 关联排队请求，`Server` 逐帧交付，升级时移交已读字节 |
| 原生 I/O | [transport/](transport/stream.mbt) | `Peer` 与 `serve` 适配 `moonbitlang/async` 的 Reader 和 Writer |
| 原生调用 | [calls.mbt](transport/calls.mbt) | 普通调用、单向通知、流式回调和服务信息查询共用超时处理逻辑 |
| 远程契约 | [discovery.mbt](transport/discovery.mbt) | 单个与批量接口发现、名称核验和缓存 |
| 认证 | [certification/](certification/) | 契约、会话顺序、测试向量以及客户端和服务端 |

[连接与错误手册](docs/protocol.md)说明如何接入自己的字节流、检查错误和交接升级后的连接。

## 检查与互通

[CI](.github/workflows/ci.yml) 校验编译器版本，并将上面五个示例的实际输出逐行与本页对照。核心行为可通过以下测试复查。

| 行为 | 测试入口 |
| --- | --- |
| 接口语法、命名冲突和类型引用 | [接口定义](interface_wbtest.mbt) · [数组与字典前缀](prefix_wbtest.mbt) |
| UTF-8、NUL 分帧、异常输入和 EOF | [字节切分](wire_wbtest.mbt) · [关闭后的输入](framing_test.mbt) |
| 坏帧之前的合法回复 | [逐字节切分](delivery_wbtest.mbt) · [原生回调顺序](transport/delivery_test.mbt) |
| 调用顺序、批量预校验和协议升级 | [请求批次](batch_wbtest.mbt) · [原生流水线](transport/pipeline_test.mbt) |
| 服务发现、超时和错误处理 | [契约缓存](transport/catalog_test.mbt) · [原生调用](transport/calls_test.mbt) |
| Test01 至 Test11、单向通知和会话隔离 | [认证正反例](certification/exchange_wbtest.mbt) · [双会话交替处理](certification/session_test.mbt) |

```sh
moon fmt --check
moon check --deny-warn
moon build
moon test --target all
moon test --target all --release
moon test --target wasm-gc
moon test --target js
moon check --target native --deny-warn
moon build --target native
moon test --target native
```

[CI](.github/workflows/ci.yml) 还在运行器临时目录检出固定版本的 Python 参考实现，直接读取其认证接口文件并分别以两端为客户端进行 TCP 测试。接口名按官方语法允许 ASCII 大小写，方法、类型和错误名要求大写字母开头。

## 范围与来源

本库不提供服务激活（FD3 / systemd socket activation）、解析器守护进程（resolver）、桥接（bridge）、HTTP 代理或静态代码生成器。

本项目使用 MoonBit 独立实现，未复制任何上游实现源码。许可证为 [Apache-2.0](LICENSE)。接口签名和互通数据按以下公开资料核对。

- Varlink 规范的 [Interface Definition](https://varlink.org/Interface-Definition)、[Method Call](https://varlink.org/Method-Call)、[Protocol](https://varlink.org/#protocol)、[Service](https://varlink.org/Service) 与 [Language Bindings](https://varlink.org/Language-Bindings)。
- [libvarlink 的接口输入向量](https://github.com/varlink/libvarlink/blob/2ad4ec7ca62e148dbf0ad98646ec68c2e7e8a88e/lib/test-interface.c)（Apache-2.0），用于合法、非法、注释和原文往返测试。
- [varlink/python](https://github.com/varlink/python/tree/f7c4c6030772b5924a5ef489e2b2c457ac6af9c6/varlink/tests)（Apache-2.0），用于核对认证契约、消息内容和双向互通。
