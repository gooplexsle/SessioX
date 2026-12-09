# Codex 官方接口能力评估

本文记录应用依赖的 Codex App Server、Codex CLI 与 Ghostty 官方接口及其限制。Codex App Server 仍标记为 experimental；协议升级后需重新核验兼容性。

## 结论

按项目目录分组、会话列表、历史浏览、归档与取消归档、删除会话和在 Ghostty 中恢复会话都有直接的官方接口路径，可以实现。

“识别这台 Mac 上任意终端正在运行哪个 Codex 会话”缺少已验证的全局接口保证，不纳入本版。状态只在所连接 App Server 的范围内成立。未知应保持未知，不能用修改时间、PID、日志追加、文件锁或窗口标题去猜。

| 需求 | 官方入口 | 本版决定 |
| --- | --- | --- |
| 按项目组织会话 | `thread/list` 的 `cwd` | 项目列表仅从返回的 Codex 已有会话自动聚合，按规范化后的完整目录路径分组 |
| 会话列表与归档查看 | `thread/list`、`cursor`、`archived` | 支持；启动和手动刷新时读取 |
| 归档与取消归档 | `thread/archive`、`thread/unarchive`，`threadId` | 用户操作后调用；归档尝试处理派生子会话，取消归档仅恢复目标，成功后重新读取列表 |
| 老格式对话 | `thread/read`，`includeTurns: true` | 支持；不自行读取底层存储 |
| 分页格式对话 | `thread/items/list`，`cursor`，`sortDirection` | 支持；首次只读最新一页，后续使用返回的游标逐页加载更早内容 |
| 继续历史会话 | `codex resume <ID> --cd <DIR>` | 支持；交给所选终端恢复，不自动发送提示词 |
| 永久删除会话 | `thread/delete`，`threadId` | 用户确认后执行；活动及已归档会话均可直接删除，同时删除派生子会话。不删除项目文件，不直接删除内部历史文件 |
| 批量删除 | 对已确认的会话逐条调用 `thread/delete` | 支持项目范围和全局已归档范围；只选择当前筛选下的可见结果，一次确认；非原子操作，结果未知时停止后续请求，不自动重试 |
| Ghostty 复用现有窗口 | 官方 AppleScript 字典的 `front window`、`new tab in … with configuration …` | 支持；在最前窗口中新建标签页，仅无窗口时调用 `new window` |
| Ghostty 打开目录与运行 Codex | 官方 `surface configuration` 的目录、命令、环境变量字段 | 支持；直接发送原生 Apple Events，无启动脚本、剪贴板或模拟按键 |
| Terminal / iTerm2 打开目录与运行 Codex | `NSWorkspace.open` 指定终端应用打开 `.command` 文件 | 支持；一次性启动文件执行后自行删除，不做终端窗口或进程监测 |
| 当前服务内的会话状态 | `ThreadStatus`、`thread/status/changed` | 只在详情展示，并注明服务范围 |
| 当前服务载入的会话 | `thread/loaded/list` | 不作为“正在执行”的依据 |
| 任意外部终端的全局状态 | 未验证到能保证覆盖所有实例的官方接口 | 不实现，不猜测 |
| 精确定位原 Ghostty 标签页或接管原 TTY | 未验证到 Codex 官方窗口映射或终端接管 API | 不实现 |

分页读取每次只调用一次 `thread/items/list`，使用 `limit: 100`、`sortDirection: "desc"`，并将整页可见消息按时间正序展示。100 是原始历史项数量，不是保证显示的消息数量；应用不会为了凑足可见消息而自动连续扫描多页。响应的 `nextCursor` 用于下一次“加载更早”，新旧页按消息 ID 去重后合并；无可见消息的页面仍保留游标。旧 `legacy` 格式继续使用 `thread/read` 的兼容路径。

会话内容缓存仅保存在应用内存中，手动刷新更新缓存；缓存不读取或维护 Codex 内部存储。长消息的分段展开只影响显示，复制和导出使用已加载消息的完整原文。

`thread/archive` 接收 `{threadId}`，成功响应为空对象。官方会尝试归档通过 spawn 产生的派生子会话，部分后代失败不一定让整个请求失败；只有实际归档的会话才会发出 `thread/archived`。应用不根据目标会话的成功响应推断全部后代状态，完成后重新读取活动及归档列表（含子代理）。`thread/unarchive` 返回 `{thread: ...}`，仅承诺恢复目标会话并发出 `thread/unarchived`；应用校验返回的会话 ID 与请求一致。

删除入口捕获待确认的会话 ID 和数据源连接，不随用户之后切换选中项而改变目标。官方 `thread/delete` 对持久化的活动或归档会话执行永久删除，也会处理其派生子会话；已归档会话无须先取消归档，临时会话不支持此操作。应用没有删除撤销或回收站。应用不对外部终端是否仍在运行作推断，具体能否删除以官方返回为准。成功后重新调用 `thread/list` 获取权威剩余记录，并处理 `thread/deleted` 通知；若删除已成功但刷新失败，明确区分这两个结果，提示手动刷新。

“选择”“全选”“反选”仅针对当前项目或全局归档范围中，搜索及“会话 / 已归档”筛选后可见的记录；确认数量是所选会话数，不含派生子会话。批量删除按确认时的选择快照逐条发送请求，已确认成功的记录即时移除；明确的 RPC 拒绝记录后继续，结果未知、超时或断连则停止后续请求，不自动重试。没有未知结果且至少一项成功时，最后统一读取完整列表；全部被明确拒绝时保留错误。未知结果通过完整列表刷新核对，已成功的操作不会回滚。切换项目或侧栏范围退出多选，搜索、归档筛选及列表更新仅保留仍可见的选择。

`attached thread` 是独立于 spawn 的附属关系，普通列表可能隐藏这些会话。官方 `thread/delete` 会在仍有附属会话时拒绝删除。应用仅在错误码为 `-32600` 且消息完整匹配官方格式时提取阻塞 ID；用户点击“查看附属会话”后才发送稳定的 `thread/read {threadId, includeTurns:false}`，不读取正文。响应未提供归档状态时保持未知。附属会话必须在查看元数据后单独确认删除；应用不自动递归删除，也不自动重试原会话，不为此启用实验接口或访问内部存储。

## 对运行状态的解释

`ThreadStatus` 暴露 `notLoaded`、`idle`、`active`、`systemError`；`activeFlags` 可表示 `waitingOnApproval`、`waitingOnUserInput`。这些值属于当前服务的运行状态，而不是机器上的进程清单。

- `notLoaded`：未载入当前服务。外部实例可能仍在工作。
- `idle`：当前服务内处于空闲状态。也不能据此判断其他实例。
- `active`：当前服务正在处理该会话；等待审批或用户输入是更细的活动标志。
- 连接断开或未知状态：显示未知，不保留确定的运行结论。

当前应用启动独立 App Server 来读取历史。浏览不会调用 `thread/resume`，也不会改变用户终端的连接关系。接收到官方状态通知时，只更新该连接范围内的记录。此应用没有周期性状态查询。

应用不自动启动或重启共享 daemon，不强制用户改变既有终端工作流，也不宣称能监测所有终端中的会话。

## 接口与验证依据

- [OpenAI Codex App Server 官方文档](https://developers.openai.com/codex/app-server/)
- [官方归档与取消归档说明](https://developers.openai.com/codex/app-server/#archive-a-thread)，包含派生子会话与通知范围。
- [OpenAI Codex CLI 官方命令参考](https://developers.openai.com/codex/cli/reference/)
- [OpenAI Codex App Server 协议文档](https://github.com/openai/codex/blob/main/codex-rs/app-server/README.md)，补充分页历史等协议契约。
- [Ghostty 官方命令配置](https://ghostty.org/docs/config/reference#command)及 [工作目录配置](https://ghostty.org/docs/config/reference#working-directory)。文档明确说明 `-e` 接收已展开参数并禁用额外 shell 展开。
- Ghostty 安装包公开的 `/Applications/Ghostty.app/Contents/Resources/Ghostty.sdef` 字典及 [官方 1.4.0 AppleScript 接口实现](https://github.com/ghostty-org/ghostty/blob/v1.4.0/macos/Sources/Features/AppleScript/AppDelegate%2BAppleScript.swift)。字典定义 `new tab`、目标窗口及 `surface configuration`；官方实现明确按现有窗口建立标签页。
- [Ghostty 官方 macos-applescript 配置](https://ghostty.org/docs/config/reference#macos-applescript)，默认开启。macOS 自动化授权属于系统要求；被拒绝或接口失败时，本应用报错，不回退为新实例启动。

会话的磁盘 `path` 字段属于不稳定接口，本应用不使用它。Ghostty 自动化需获得 macOS 系统授权；被拒绝或接口失败时，本应用报错，不回退为新实例启动。

## 实现边界

测试不对真实历史执行变更。应用不发送 `turn/start`、`thread/resume` 或配置写入 RPC；继续会话由用户操作后交给官方 CLI，不附加权限绕过选项。单次请求超时只结束失去响应的 RPC，不用于周期性状态查询。

未知格式会明确报错，不回退到私有文件读取。
