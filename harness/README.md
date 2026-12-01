# 工具数量退化的小脚本

*A scratch script I used while poking at this. Chinese below, short English note at the end.*

这是我自己折腾时写的一个小脚本，不是工具包，也不打算维护。
它的作用只有一个：**看看同一个模型，工具给多了以后会不会开始犯傻。**

我最初就是这么发现问题的——给了 14 个工具，它开始在同一条消息里反复发同一个调用、参数还是空的。
后来把过程攒成了这么个能重跑的东西，顺手放上来，你要是也在折腾本地模型接 MCP，可以拿去改。

先说清楚：**它复现不了我笔记里那个"一步 42 次调用"的场面。**
那个规模依赖我当时真实后端的返回体形状，我这里复刻不出来。
这个脚本能做的，是让你看到**退化开始的迹象**：重复调用、卡在步数上限、答非所问。

---

## 怎么跑

```powershell
# 默认连本机 8080，没有 key
.\run.ps1

# 只跑 14 个工具那一档，先看能不能跑通
.\run.ps1 -Tiers 14 -MaxSteps 3

# 带 key
.\run.ps1 -ApiKey 'your-key' -Model 'your-model-name'
```

输出大概长这样：

```
tools answered loops calls dup_calls
----- -------- ----- ----- ---------
    3 5/5          0     9         0
    6 5/5          0    10         0
    9 4/5          1    13         0
   14 4/5          1    14         1
```

- `answered`：5 个用例里几个给出了最终回答。**只要出了字就算，不代表答对。**
- `loops`：几个撞到了步数上限还没回答
- `dup_calls`：完全相同的工具名 + 参数出现了几次

每个用例的完整过程写在 `logs/tools<N>-<case>.txt`，里面有每一步的 `finish_reason`、
每个调用的**原始参数**、返回体大小和开头一段（默认 2000 字符以内全文，超出会截断并标注）。
想看它怎么犯傻的，直接翻这些文件。

> 注意：3/6/9/14 这几档**不只是"工具数量"变了**，给的是前 N 个工具，
> 所以每一档能用的功能也不一样（3 档没有 `origin_read`，写不了笔记之类）。
> 也就是说这不是严格的单变量对照——真要分离"数量"和"功能"，得设计成每次都补一个等价的无用工具。
> 我没做这一步，所以下面的数字只能读成"工具面扩大时的整体退化"，不能归因到数量本身。

`-ResultChars` 控制返回体截断长度（默认 2000）。**截断可能把 JSON 从中间切断**，
模型看到的就不是一个完整的 JSON，表现可能因此变差——这是这个 harness 自带的干扰项，
调大或关掉（设成一个很大的数）再对比，才知道是不是它造成的。

---

## 它在假装一个后端

脚本不连任何真实服务，`Invoke-StubTool` 里手写了四种返回，都来自我当时观察到的样子：

| 工具 | 返回什么 |
|---|---|
| `memory_search` / `chat_search` / `evidence_check` | 结构化错误 `ok:false` |
| `catalog_list` | 空结果 |
| `origin_search` | 10 条 × 24 个字段的大 JSON，id 有四种不同前缀 |
| `memory_read` / `origin_read` | 参数对了就成功，`entry_id` 只认 `oe_` 开头 |
| 写入类 | 成功 |

那个混合前缀是故意的——真机上就是这么把我卡住的：模型拿到 `m_` 开头的 id，塞进 `entry_id`，报错，重试。

两个开关：

- `-Friendly` 把错误换成一句人话（"没找到，别再试了"）
- `-Guard` 在系统提示里加一句"别重复相同调用"

我当时两个都开了也没救回来，最后是靠把工具砍到 3 个解决的。你可以自己试试看是不是也一样。

---

## 换成你自己的工具

1. 改 `tools.json`，换成你的工具定义
2. 改 `cases.json` 里的 5 个用例，保持这种结构：
   一个要检索、一个检索完要读、一个不需要工具、一个查不到、一个要写入
3. 改 `Invoke-StubTool`，接你真实的后端

**返回体的形状比真实数据重要。** 你要测的是"结果长这样模型会不会懵"，不是"我的数据准不准"。

---

## 三个踩过的坑

1. **`ConvertTo-Json` 会把深层 schema 截断。**
   我在另一个脚本里用 `-Depth 15` 序列化工具数组，嵌套的 JSON Schema 被砍掉，变成了
   `{"Count":14}` 这种东西，服务端直接 500。这个脚本里改成了 `-Depth 100`；
   如果你哪天遇到同样的 500，先看请求体里 schema 是不是已经被截掉了一截。

2. **PowerShell 5.1 会按 GBK 解析没有 BOM 的 .ps1。**
   脚本里只要有一个中文字符，就可能报"字符串缺少终止符"，而且报错位置完全不指向真正的问题。
   现在的做法：脚本纯 ASCII，中文全放 UTF-8 的 JSON 里，用
   `[IO.File]::ReadAllText($p, [Text.Encoding]::UTF8)` 读。
   这两个坑我都踩了不止一次。

3. **`max_tokens` 给太少，正文会不够用。**
   我见过正文在半句停住、`finish_reason` 是 `length` 的情况，把 `max_tokens` 放大后就正常了。
   但要说清楚：**我当时没有记录思考 token 和正文 token 各占多少**（服务端没返回这个字段），
   所以"思考预算吃掉了正文"只是猜测，不是测出来的结论。
   稳妥的做法就是先给到 900 以上再看别的。

---

## 顺便：如果是"变慢了"而不是"变傻了"

去服务端日志里找这一行：

```
failed to fit params to free device memory: n_gpu_layers already set by user to N, abort
```

找到它，而且生成速度掉到原来的五分之一，那是模型溢出到内存了，不是工具的问题。
显存计数器不会报警，看着还挺正常。

---

## English note

A small scratch harness for one question: does a local model start misbehaving when you give it
too many tools? It fakes a backend (errors, big JSON with mixed id prefixes, strict addressing)
and runs five short cases at several tool counts.

It shows the *onset* of degradation, not the full collapse I saw on a real backend — that
depended on payload specifics I did not reproduce here. Numbers will vary with the stub.

Two gotchas are worth more than the script: `ConvertTo-Json` silently truncates deep schemas,
and PowerShell 5.1 reads BOM-less scripts as GBK, so keep scripts ASCII-only. Same for
`max_tokens` competing with a reasoning budget.

Take it, change it, don't expect support.
