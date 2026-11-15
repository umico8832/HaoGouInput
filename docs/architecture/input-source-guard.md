# 按应用保持输入源

## 使用范围

入口为“常用 → 输入源保持 → 按应用设置…”。独立窗口提供应用列表、开关、临时暂停和辅助功能授权，主题与置顶状态沿用打开它的设置窗口。默认关闭；添加应用不启用，删除最后一个应用会关闭。

仅在白名单应用的普通输入框中，把 ABC 尝试恢复为好狗。好狗内部的 Shift 中英文切换保持原样，其他输入法不处理。密码框、安全输入、权限不足和焦点不明时跳过。同一输入框最多尝试一次，两秒内最多三次；执行前复查应用、焦点和输入源。暂停、关闭、休眠、配置改变会取消未执行请求，系统拒绝或再次切走后让步。这是有限恢复机制，无法覆盖系统对受限输入框的要求。

## 代码与边界

| 部分 | 文件与职责 |
|---|---|
| 输入进程接入 | `input_source_guard_client.h/.mm`：后台读取独立开关配置，异步请求辅助程序，不调用引擎 |
| 设置入口 | `preferences_customization.mm`：常用页随正文滚动的按钮，其他页不显示 |
| 辅助程序入口 | `input_source_guard_production_main.swift`、`input_source_guard_production_context.swift`：宿主、来源、资格及系统版本检查 |
| 设置与保存 | `input_source_guard_settings.swift`、`input_source_guard_storage.swift`：应用列表、原子保存、失败回退、暂停 |
| 策略与调度 | `input_source_guard_policy.swift`、`input_source_guard_coordinator.swift`：资格判断、次数限制、过期请求取消 |
| 启动命令 | `input_source_guard_launch.swift`：无参数启动等待本地请求，显式后台和设置命令保持兼容 |
| 系统接口 | `input_source_guard_mac.swift`：公开 TIS、辅助功能观察，独立工作队列查询焦点 |
| 生命周期与沙盒 | `input_source_guard_service.swift`、`input_source_guard_platform.h/.m`：进程锁、观察者回收、退出和权限边界 |
| 构建及测试 | `build_input_source_guard.py`、`run_input_source_guard_tests.py` 与专项测试 |

以上文件均在 `work/`。辅助程序内嵌于 `Contents/Helpers/HaoGouInputGuard.app`，独立进程运行，不链接原引擎。不新增原生引擎补丁，不改候选、词库学习及统计。原生保护范围由[核心边界](core-boundary.md)维护。

辅助程序使用 `LSUIElement` 代理应用类型，允许明确打开设置时显示窗口；开发用的纯后台命令行程序仍使用 `LSBackgroundOnly`。辅助包身份由构建器提供，设置通知按输入源隔离，防止系统复用其他身份的设置程序。

启用后，输入法启动时可恢复辅助程序；关闭且设置窗口关闭后退出。没有新增 LaunchAgent、登录启动项或持久诊断记录。如果登录后只有 ABC 运行、好狗未启动，辅助程序不会自行启动。后台恢复不显示或激活窗口，显式打开设置的重复请求使用标识去重。

设置按钮不依赖 NSWorkspace 参数或环境：沙盒启动时这些值可能被系统丢弃。辅助程序无参数启动后等待源内消息；窗口打开后回传绑定请求的确认。六秒内没有启动回调或有效确认即报告失败，空闲辅助程序五秒后退出。重发和旧确认不会再次打开窗口。

配置单独放在 `project.PROFILE` 下的 `InputSourceGuard/configuration.json`，字段为 `schema`、`enabled`、`applications`、`source`，只保存应用标识。最多 64 项，有大小、类型、归属和链接检查。启用先保存关闭草稿，准备运行成功后再原子提交；失败维持关闭。

焦点查询不取文字、选区、网址或按键。网络、执行子程序、写程序包和启动目录均被沙盒拒绝；正式运行也拒绝读取个人词库、学习及统计，只允许独立配置目录和系统登记所需的程序元数据。仅打开设置时也建立沙盒，失败退出。自定义沙盒接口已被系统标记为弃用，后续系统兼容仍需验收。

## 验收门槛

构建器检查隔离前台报告、测试源、中文恢复、应用切换、完整源码哈希和系统版本，无强制放行参数。`frontend_validated()` 只认定 L2 证据；宿主及辅助程序的生产资格还受 `PRODUCTION_RESTORE_RELEASED` 独立锁约束，在用户正式环境 L3 确认并批准开放前维持 false，见[重大决定 D8](decisions.md#d8-输入源保持在真实验收前锁住)。

```sh
make build
make verify
make verify-input-guard
```

`make verify` 使用合成资料，覆盖策略、异步调度、设置保存、沙盒和进程退出，不登记或选择输入源。窗口检查使用后台 AppKit；启动请求由隔离程序捕获。测试里的模拟就绪回调不等于实际中文恢复。

`python3 work/run_input_source_guard_ui.py` 是另行执行的真实设置窗口检查：只打开隔离副本的辅助设置窗口，在内屏检查显示、关闭和进程回收，不登记输入法、不选择输入源、不发送按键。该检查不替代自动恢复及中文上屏验收。

`python3 work/run_input_source_guard_launch_tests.py` 补验真正的按钮启动链路，保持父设置进程的沙盒，通过 NSWorkspace 实际拉起独立辅助进程，核对空参数启动、本地窗口确认及内屏显示。它只用于界面启动，不能替代中文输入验收。加上 `--picker-mode select` 会在选择器中选中合成应用并确认，核对名单保存及列表刷新；不添加正式白名单。

后台预检查：

```sh
PYTHONDONTWRITEBYTECODE=1 python3 work/run_input_source_guard_tests.py --new-session
```

报告在 `work/build/input-source-guard/verification.json`。真实输入源不可用时，不显示验收窗口、不发送按键；不得用正式输入源或个人词库代替。

自动恢复的隔离取证入口为 `make accept-input-guard`，可用 `SESSION=/绝对路径/HTxxx` 复用会话。它为 HT 身份构建独立取证辅助程序和名单内、名单外两个测试客户端；辅助程序通过系统后台启动，先在自身进程检查辅助功能权限，不弹授权请求。缺权限时返回 `pending_accessibility`（L1），不登记或选择输入源、不显示窗口、不发按键。只想检查权限时使用 `make accept-input-guard PENDING_ONLY=1`，即使已有权限也不进入前台。

报告中的 `authorization.name`、`authorization.path` 给出须在“系统设置 → 隐私与安全性 → 辅助功能”手动添加的具体辅助程序，名称含 HT 编号，路径为该会话 `HaoGouInput.app/Contents/Helpers/HaoGouGuardFrontend.app`。授权后执行报告的 `resume_command`；此命令复用同一会话、程序和签名，不重建辅助程序。会话程序哈希改变会拒绝运行；源码变更后不能用旧会话出具当前资格，应另建会话并重新授权。待续会话须保留，开发清理只默认保留最近两份会话，继续大量测试前应先完成授权与取证。

权限和测试源就绪后，工具在内屏打开名单内测试输入框，先建立 HT 输入上下文，再启动实际 `GuardRuntime`。测试把输入源切成 ABC，观察辅助程序自动恢复为 HT，随后仅向测试窗口自己的事件队列发送 `meiguo` 和空格，要求未标记的上屏文字严格为“美国”；恢复之后不强设输入上下文。随后检查同一输入框再次切 ABC 会让步、切到名单外应用保持 ABC、回到原输入框仍让步，以及回到名单内新输入框后再次恢复并上屏“美国”。失焦、超时、恢复失败或中文不符均不能生成通过资格。

会话报告和权限证据放在 HT 数据根目录的 `guard-frontend/`，构建器读取的汇总为 `work/build/input-source-guard/frontend-verification.json`。只有真实前台观测全部满足、源码及会话程序哈希未变、系统版本一致时才写入通过字段（L2）；pending 和失败会替换旧汇总，`frontend_validated()` 返回 false。结束时停止本次辅助程序及测试客户端；仅在仍由测试控制的输入源与焦点上恢复原状态，不覆盖用户后续选择。

L3 清单唯一维护在[验收清单的“输入源保持”一节](../development/acceptance-checklist.md#输入源保持)。L2 通过后，由用户另行授权安排受控正式环境 L3；任何临时开放或正式安装替换也须单独授权。记录保存至本地 `outputs/input-source-guard-l3.md`：写明受测版本、提交号、macOS 版本、对应 L2 报告位置，以及用户本人对每个清单项目确认的日期、应用、操作和实际结果；未测项写待验，失败项附补测结果。Agent 不代填用户确认。确认结论在项目状态中汇总并链接记录；全部 L3 项通过且用户明确批准后，另开变更开放日常构建。本取证入口不修改正式资格、正式安装或生产开关，不能用 L2 报告自动解除 D8 的政策锁。

## 系统边界与限制

HT 身份、测试源就绪条件和 `pending_system_enablement` 行为见[测试与验收](../development/testing.md#测试隔离与-ht-会话)，具体缺口由[项目状态](../project/status.md)维护。

`TISSelectInputSource` 是同步系统调用，发出后不能撤回；切换会触发原输入法激活与停用，不能保证客户端绝无卡顿。部分应用缺少焦点通知，可能要等下次应用或输入源事件再判断。真实验收清单应覆盖父子源启用与选择、恢复后的中文上屏、选词、连续输入、应用与输入框切换、密码框、权限变化、睡眠恢复及选择期间关闭功能。

## 参考资料

- [Input Source Pro](https://github.com/runjuu/InputSourcePro/tree/2.13.2)：参考事件取消和兼容边界，不采用临时激活窗口或模拟快捷键。
- [其焦点观察修复](https://github.com/runjuu/InputSourcePro/pull/144)：参考失效进程、观察者及过期结果处理。
- [macism](https://github.com/laishulu/macism)：核对表面选择与实际接管的区别，不使用私有 TSM。
- [小企鹅 macOS 的安全输入处理](https://github.com/fcitx/fcitx5-macos/blob/d31733edee0975619e753350d323757f595b7734/src/controller.swift)：参考受限输入边界。
- [Apple 的 Launch Services 配置说明](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)：代理应用与纯后台应用的区别。
- [Meltype 的父输入法启用问题](https://github.com/yksr-melt/Meltype/issues/21)、[修复讨论](https://github.com/yksr-melt/Meltype/pull/23)：相似登记现象，其办法未能解除本机阻碍。
