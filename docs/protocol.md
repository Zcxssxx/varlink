# 连接与错误手册

## 读懂契约

`parse(source)` 解析单个接口。失败时 `InvalidDefinition(line, message)` 给出从 1 开始的行号。`Interface.source` 保留空白、注释及原始换行。`description` 和 `docs` 分别包含接口与成员紧邻的文档，空行会切断关联。成员共用一个命名空间，类型可以向前引用。

从 `schema.members.get(name)` 取出 `Method(input, output)`，分别用 `schema.invalid(input, parameters)` 和 `schema.invalid(output, parameters)` 检查请求和成功回复。对声明的错误使用 `Fault(fields)` 中的形状。`None` 表示合法，`Some("items[1][a]")` 表示数组第二个元素内的字典键 `a` 不合法。服务分派会自动运行这些检查。`Client::checked([schema])` 对排队调用自动执行相同的校验，`Client::new()` 只检查报文和调用顺序。

| 契约 | JSON 表示与边界 |
| --- | --- |
| `bool`、`string` | 布尔值和字符串，不做隐式转换 |
| `int`、`float` | 有符号 64 位整数、有限双精度数。解帧时保留数字原文，避免大整数转发时舍入。发送超出双精度精确整数范围的值时，用 `@json.parse(text, preserve_number_repr=true)` 构造数值 |
| `object`、`any` | 前者要求 JSON 对象，后者接受任意非空值，包括空数组与空对象 |
| `(red, green)` | 字符串 `"red"` 或 `"green"`，大小写敏感 |
| `(key: T)` | 具名字段对象。拒绝未声明字段和缺失的必填字段 |
| `[]T`、`[string]T` | 按下标逐项检查数组，按键逐项检查字典 |
| `[string]()` | 集合 `{"a":{},"b":{}}`。空集合为 `{}` |
| `?T` | 字段可以省略或显式传 `null`。数组中的 `null` 需要元素类型可空 |

例如 `?[]?[string](red, green)` 接受 `null`、`[]` 和 `[null,{"a":"red"}]`。`[{"a":null}]` 中的值必须是枚举成员，因此会被拒绝。数组和字典前缀 `[]`、`[string]` 是完整符号。括号内部不能插入空白、换行或注释，例如 `[ ]int` 和 `[ string ]int` 都会在解析时被拒绝。

## 客户端如何选择契约

`Client::checked([])` 自带 `org.varlink.service`。通过 `client.register(schema)` 追加已解析的接口，用 `client.contract(name)` 按名查询。重复注册会失败，已经排队的请求仍按原契约检查。

- 请求在写入前校验，包括 `oneway`。未注册的接口、未声明的方法和非法参数都会抛出 `ProtocolError`。更正请求后可以继续使用连接。
- 回复到达时，按队首请求的输出形状逐帧校验。错误只允许来自该接口或标准服务接口。远端返回非法字段时，客户端报告方法名和字段路径，清空队列并停止接收。
- 合法的远端错误通过 `Delivery.response.error` 返回，调用方可读取 `parameters` 了解详细信息。它只终止当前调用。

`Peer::checked` 提供相同的规则。调用 `peer.discover(name)` 时优先返回本地契约。未命中时，客户端发送 `GetInterfaceDescription`，解析原文并核对名称后才缓存结果。仅在信任服务端提供的接口定义时使用远程发现。若需要固定某个版本，请预先安装独立保存的本地定义。

| 发现结果 | 应用如何处理 |
| --- | --- |
| `BusyPeer` | 先收完已经排队的回复，再重试发现请求 |
| `UncheckedPeer` | 使用 `Peer::checked` 创建需要自动发现的客户端 |
| `InvalidInterfaceName(name)` | 修正本地接口名，未发出请求 |
| `RemoteFailure(error, parameters)` | 读取远端错误，例如接口未安装 |
| `UnexpectedInterface(want, got)` | 检查服务返回的名称，返回的契约未安装 |
| `DefinitionError` | 返回的定义无法解析，检查报告的行号 |

## 批量发现与缓存

在受信任的服务上，可先调用 `peer.get_info()`，再将其 `interfaces` 传给 `peer.discover_many(names, timeout_ms=5000)`。返回数组与输入逐项对应，重复名称保留位置，已缓存的定义直接复用。每个缺失名称只查询一次。全部命中缓存时无需等待空闲连接。

所有名称都在发送前检查。客户端先收完这一批符合线协议的回复，再按请求顺序解析接口定义。任一查询返回服务错误、错误的接口名或非法定义，都不会安装这批新定义，已有缓存不变，连接可以继续使用。超时或非法回复帧会中止连接。手动加载本地定义时，`client.register_many(schemas)` 同样先检查整批，遇到重名会拒绝整批。

## 批量调用与回调

以下异步片段使用[原生调用测试](../transport/calls_test.mbt)中的计数器契约。`Watch` 返回两条中间回复和一条终止回复。`Read` 读取 `Set` 写入的值。

```moonbit
ignore(peer.discover("example.counter"))
let calls = [
  @varlink.call("example.counter.Set", oneway=true, parameters={"n":7}),
  @varlink.call("example.counter.Watch", more=true, parameters={"stop":false}),
  @varlink.call("example.counter.Read"),
]
peer.pipeline(calls, (index, delivery) => {
  println("\{index} \{delivery.response.parameters.stringify()}")
}, timeout_ms=5000)
```

```text
1 {"n":1}
1 {"n":2}
1 {"n":3}
2 {"n":7}
```

- 下标从 0 开始。单向请求占用输入位置，永远不会触发回调。`pipeline` 依次等待每次回调完成，包含终止回复和合法的远端错误。错误只结束对应调用。
- 整批共享一次超时，覆盖双向读写和回调。最后一条写入完成且所有应答处理完毕后才返回。回调中请勿直接操作底层 `client` 或复用连接发起新调用。
- 只有最后一条请求可以指定 `upgrade=true`。成功后先处理 `peer.client.tail` 中已读出的字节，再从底层句柄继续读取新协议。拒绝升级的错误回复会解除发送锁。
- 使用自己的传输时，`client.send_batch(calls)` 会在原有队列之后追加回复位置。先校验并编码所有请求，任一项不合法则原队列保持不变。调用方按顺序写出返回的帧，并及时读取回复，避免双方同时阻塞在写入上。

整批预校验只保证本地拒绝时零写入。开始写入后，部分调用可能已执行。读写失败、回调抛错或超时后应关闭底层句柄，不能假定服务端已回滚。大批量请求应拆分发送，以控制预编码占用的内存。

## 超时与流式回调

`request`、`notify`、`stream`、`get_info` 和需要访问远端的 `discover` 使用空闲的 `Peer`。如果已有未完成的调用或正在读写，这些操作会抛出 `BusyPeer`，保留原有队列。命中缓存的 `discover` 无需占用连接。

以下片段假定连接上有一个已注册的计数器服务，接口与[原生调用测试](../transport/calls_test.mbt)一致。

```moonbit
ignore(peer.discover("example.counter", timeout_ms=3000))
peer.notify("example.counter.Set", parameters={"n":7}, timeout_ms=3000)
let current = peer.request("example.counter.Read", timeout_ms=3000)
println(current.parameters.stringify())
let last = peer.stream("example.counter.Watch", item => {
  println(item.parameters.stringify())
}, parameters={"stop":false}, timeout_ms=5000)
match last.error {
  Some(name) => println(name)
  None => println(last.parameters.stringify())
}
```

`stream` 仅将 `continues=true` 的中间回复传给回调，每次都会等待回调完成。最后一帧通过返回值交付一次。上例的回调依次收到 1 和 2，返回值携带 3。服务端只回一帧时，回调不会执行。

| 结果 | 处理方式 |
| --- | --- |
| `request` 或 `stream` 收到合法远端错误 | 读取终止回复的 `error` 和 `parameters`，可继续调用 |
| `get_info` 或 `discover` 收到合法远端错误 | 捕获 `RemoteFailure(name, parameters)`，可继续调用 |
| 超时时间小于等于零 | 在发出请求前抛出 `InvalidTimeout`，修正后可重试 |
| 超时、读写失败、回调抛错 | 客户端中止连接状态并丢弃等待队列。调用方应关闭底层句柄并建立新连接 |

`timeout_ms` 以毫秒计，省略时不设置时限。计时从本地参数校验通过后开始，覆盖写入、等待读取和异步回调，收到中间帧不会重置计时。超时抛出 `@async.TimeoutError`。单向通知只等待写入。超时无法确认服务端是否已经执行有副作用的操作，请根据业务语义决定是否重试。

## 同一块中出现坏帧

假设流水线上连续发送了两个请求，第一条回复合法，第二条回复含非法 JSON。无论它们分两次读取还是在同一块里到达，第一条回复都只交付一次。客户端在发现坏帧时立即关闭协议状态，清空等待队列，丢弃坏帧及其后的字节。

- 若当前块没有完整合法回复，`client.feed(chunk)` 当场抛出 `ProtocolError`。
- 若当前块已有完整合法回复，`feed` 先返回它们。处理完这些回复后，请立即调用 `client.check_error()`。它会重复报告原始错误，下一次收发或 `finish()` 也会报告。此时即使 `pending() == 0` 也不能假定所有请求都已成功。
- 手动使用 `peer.receive()` 时同样在处理后调用 `peer.client.check_error()`。`pipeline` 会自行在回调后检查，`stream` 遇到坏的终止帧时会先交付此前的中间回复，再报告失败。发生协议错误时，调用方应关闭底层句柄。

符合契约的远端错误仍是一条合法的终止回复，例如 `PermissionDenied` 仅终止对应调用，后续请求可以正常完成。

## 发送、读取、终止

每条连接独占一对相应的编解码状态。多条服务端连接可以共用同一份 `Service`。在开始分派前安装全部契约与处理器。

1. 调用 `Client.send(call)` 并完整写出返回的字节。可以连续写入多个请求。单向调用不进入等待队列。
2. 每次读取后将原始字节传给 `Server.feed`，循环调用 `Server.next()`，每得到一帧就完整写出。`None` 表示需要更多输入或已经升级。服务端在前一条回复写出后才应请求下一条，以便让慢速接收方控制生成速度。
3. 客户端用 `Client.feed` 消费读取到的字节块。一次读取可能返回零条或多条 `Delivery`。每条都带原调用的 `target`，同名调用按先后次序匹配。
4. 正常 EOF 时调用 `finish()` 检查残帧与未完成请求。收到非法回复或 I/O 失败时，原生适配器会调用 `client.abort()` 清空队列，`client.is_closed()` 随即为真。自行接入传输层时，写入失败后也应调用 `client.abort()` 并关闭底层连接。若主动取消持续订阅，直接关闭连接。
5. 使用原生适配器时，`@transport.Peer::new(reader, writer)` 提供 `send` 和 `receive`，`@transport.serve(service, reader, writer)` 负责服务端循环。句柄由调用方关闭。参见 [TCP 示例](../examples/tcp/main.mbt)。

同一 `Peer` 可交替发送和接收。请等待上一笔写操作结束后再写入，读操作也应逐次执行。发出多个请求后再统一读取仍支持流水线。

默认每个 JSON 载荷最多 16 MiB，不计 NUL。`Framer::new`、`Client::new`、`Server::new` 和传输适配器都接受 `limit=`。分帧后才解码 UTF-8。同一个帧内的重复 JSON 键、无效 UTF-8、非 JSON、空帧以及缺少合法 `method` 的调用均导致协议错误。扩展字段应使用反向域名作为键，对象作为值。

## 调用占用连接的时间

| 请求 | 服务端 | 客户端 |
| --- | --- | --- |
| 普通调用 | 返回一次成功或错误 | 消耗队首请求 |
| `oneway=true` | 执行分派，丢弃成功与错误回复 | 下一帧归属下一条需要回复的请求 |
| `more=true` | 可只回一帧。要继续时设置 `continues=true` | 保留队首，直到省略 `continues`、显式为 `false` 或收到错误 |
| `upgrade=true` | 仅用 `bind(..., upgrade=true)` 显式允许。成功时发送一个确认帧 | 发送后暂停新请求。错误恢复 Varlink，成功交接字节流 |

`Service.bind` 为每次请求执行一次处理器。如需多条回复，使用 `Service.stream` 并为每次请求创建独立的生成器。对携带 `more=true` 的请求，单回复处理器误设 `continues=true` 时，服务端以 `InvalidParameter` 终止该调用，避免重复执行处理器。

升级成功后停止分帧。用 `Server.take_tail()` 或 `Client.tail` 取出已随握手读入的数据，先处理这些字节，再从底层流读取。原生 `serve` 在成功升级时返回 `Some(chunks)`，普通 EOF 返回 `None`。

## 服务发现与错误

先调用 `org.varlink.service.GetInfo`，读取 `vendor`、`product`、`version`、`url`、`interfaces`。再调用 `org.varlink.service.GetInterfaceDescription`，参数为 `{"interface":"org.example.catalog"}`，对返回的 `description` 执行 `parse`。

标准错误的完整名称均以 `org.varlink.service.` 开头。以下错误均终止当次调用，后续请求仍可继续。

| 名称 | 参数 | 触发条件 |
| --- | --- | --- |
| InterfaceNotFound | `interface` | 找不到接口或其描述 |
| MethodNotFound | `method` | 已安装接口中没有该方法 |
| MethodNotImplemented | `method` | 已声明方法但没有处理器 |
| InvalidParameter | `parameter` | 输入、输出或错误参数不符合契约 |
| PermissionDenied | `()` | 应用执行访问检查后返回 `denied()` |
| ExpectedMore | `()` | 处理器要求多回复，调用方未设置 `more`。可主动返回 `expected_more()` |

处理器可返回当前接口中声明的错误。例如 `reply(error="org.example.catalog.Missing", parameters={"name":"manual"})`。服务端校验错误名及参数，阻止未声明的错误通过连接。
