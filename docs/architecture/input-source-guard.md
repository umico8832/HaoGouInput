# 输入源保持

## 使用范围

设置页通过辅助程序读取状态、更改开关与应用名单、暂停和继续，并由辅助程序发起辅助功能授权。旧界面的“打开设置…”仍使用独立窗口，主题与置顶状态沿用打开它的设置窗口。默认关闭；名单是排除名单，可以为空，空名单表示所有应用都参与。添加或移除排除项不改变开关。

在所有未排除应用的普通输入框中，把 ABC 尝试恢复为好狗。自己的进程跳过。好狗内部的 Shift 中英文切换保持原样，其他输入法不处理。普通输入框按辅助功能角色认定：单行框、多行框和可编辑组合框，不要求子角色。密码框、权限不足和焦点不明时跳过。安全输入开启时，在查询焦点前和执行切换前分别读取 IORegistry 的 `IOConsoleUsers`。只有能从当前用户唯一的活动控制台会话确认 `kCGSSessionSecureInputPID` 属于其他进程，才继续按普通输入框规则判断；前台应用持有或占用者不明时让步。同一输入框尝试后 15 秒内再被切成 ABC 会让步，离开再回来也一样，防止和系统来回抢；过了 15 秒照常恢复。两秒内最多三次；执行前复查应用、焦点和输入源。暂停、关闭、休眠、配置改变会取消未执行请求。这是有限恢复机制，无法覆盖系统对受限输入框的要求。

当前源不是 ABC 时只监听输入源变化、应用切换、空间切换及睡眠唤醒等系统事件，不查询焦点，也不订阅应用的辅助功能通知。进入 ABC 后先查询前台焦点；ABC 持续时观察当前应用的焦点变化，新普通输入框可以触发一次恢复。离开 ABC、暂停、关闭、睡眠或配置变化时取消排队请求、未完成查询结果及应用订阅。焦点身份跨应用切换保留，保证 15 秒内回到已尝试的输入框仍让步。

停在 ABC 而没有恢复时，辅助程序在内存里记下最近一次的应用、原因和时间（排除应用、密码框、认不出的输入框及其角色、15 秒内让步、频率限制、好狗未启用、复核未通过、系统拒绝、无权限、读不到焦点），设置窗口状态行显示“上次没换回”。补读中途失败、随后恢复成功的不记。只在内存里，不写盘，辅助程序退出即清空。

设置页读取状态时通过系统在后台拉起辅助程序。已启用时，输入法启动也会拉起辅助程序；好狗被切走（输入法停用）时，输入法检查辅助程序是否在运行，功能开启而辅助程序不在时补拉起，一分钟内最多检查一次。

ABC 下的上下文查询因 AX 调用失败或超时而缺少结果时，从首次失败起约 0.15、0.4、1 秒补读，整段 ABC 状态最多三次，重复系统通知不重置预算。已有明确焦点、密码框、因安全输入让步、焦点不明、PID 不符、权限不足或排除应用均不触发补读；执行前复核失败仍让步。离开 ABC、暂停、关闭、休眠或配置改变会取消补读及旧查询结果；重新进入 ABC 或重新启用时建立新预算。

## 代码与边界

| 部分 | 文件与职责 |
|---|---|
| 输入进程接入 | `input_source_guard_input.h/.mm`：接入启动和停用事件，后台读取独立开关配置，按资格请求辅助程序 |
| 设置入口 | `settings_ui_guard_client.swift` 提供设置页状态和命令。旧界面的常用页按钮经 `input_source_guard_client.h/.mm` 打开独立窗口 |
| 辅助程序入口 | `input_source_guard_production_main.swift`、`input_source_guard_production_context.swift`：核对宿主、目标和资格，启动与回收服务 |
| 设置与保存 | `input_source_guard_settings.swift`、`input_source_guard_storage.swift`：应用列表、原子保存、失败回退、暂停；`input_source_guard_app_requests.swift` 接收设置和备份请求 |
| 策略与调度 | `input_source_guard_policy.swift`、`input_source_guard_coordinator.swift`：资格判断、次数限制、过期请求取消 |
| 启动命令 | `input_source_guard_launch.swift`：无参数启动等待本地请求，显式后台和设置命令保持兼容 |
| 系统接口 | `input_source_guard_mac.swift`：公开 TIS、辅助功能观察，独立工作队列查询焦点 |
| 生命周期与沙盒 | `input_source_guard_service.swift`、`input_source_guard_platform.h/.m`：进程锁、观察者回收、退出和权限边界 |
| 构建及测试 | `build_input_source_guard.py`、`run_input_source_guard_tests.py` 与专项测试 |

以上文件均在 `work/`。辅助程序内嵌于 `Contents/Helpers/HaoGouInputGuard.app`，独立进程运行，不链接原引擎。不新增原生引擎补丁，不改候选、词库学习及统计。原生保护范围由[核心边界](core-boundary.md)维护。

辅助程序使用 `LSUIElement` 代理应用类型，允许明确打开设置时显示窗口；开发用的纯后台命令行程序仍使用 `LSBackgroundOnly`。辅助包身份由构建器提供，设置通知按输入源隔离，防止系统复用其他身份的设置程序。

启用后，输入法启动时可恢复辅助程序。运行服务、独立窗口和设置页订阅全部结束后，辅助程序退出。没有新增 LaunchAgent、登录启动项或持久诊断记录。如果登录后只有 ABC 运行、好狗未启动，辅助程序不会自行启动。后台恢复不显示或激活窗口，显式打开设置的重复请求使用标识去重。

旧界面的设置按钮不依赖 NSWorkspace 参数或环境：沙盒启动时这些值可能被系统丢弃。辅助程序无参数启动后等待源内消息；窗口打开后回传绑定请求的确认。六秒内没有启动回调或有效确认即报告失败，空闲辅助程序五秒后退出。重发和旧确认不会再次打开窗口。

新设置页在出现时调用 `SettingsGuardClient.refresh()`，离开时调用 `disconnect()`。请求通过按输入源命名的 `.guardControl` 分布式通知发送，目标为本程序包中辅助进程的 PID。辅助程序核对设置进程的程序包路径，在主线程调用独立窗口共用的保存与启用逻辑。回执和主动推送走 `.guardControlState`，按订阅标识投递完整快照。客户端按序发送操作，辅助程序按订阅内的序号去重。六秒内未收到启动回调或有效回执时，客户端给出可重试的错误。新链路无启动参数、环境变量或窗口激活。

快照中的 `enabled` 是已保存的开关，`running` 是换回服务已启动，`paused` 是该服务的临时暂停状态。`accessibilityGranted` 取辅助程序自身的权限。开关、暂停、名单、运行服务及最近未恢复记录变化时，辅助程序主动推送。权限由辅助程序在有设置页订阅时每两秒复查，订阅释放或设置进程退出后停止复查。排除名单仅传应用标识，设置进程通过系统查找名称与图标。设置读取失败及操作失败以短文案返回。

配置单独放在 `project.PROFILE` 下的 `InputSourceGuard/configuration.json`，采用 schema 2，字段为 `schema`、`enabled`、`excluded`、`source`，排除名单只保存应用标识，可以为空。schema 1 文件一律按关闭、空排除名单读取，不迁移旧名单。最多 64 项，有大小、类型、归属和链接检查。启用先保存关闭草稿，准备运行成功后再原子提交；失败维持关闭。

焦点查询不取文字、选区、网址或按键。网络、执行子程序、写程序包和启动目录均被沙盒拒绝；正式运行也拒绝读取个人词库、学习及统计，只允许独立配置目录和系统登记所需的程序元数据。仅打开设置时也建立沙盒，失败退出。自定义沙盒接口已被系统标记为弃用，后续系统兼容仍需验收。

## 验收门槛

构建器按 [D8](decisions.md#d8-输入源保持在真实验收前锁住) 检查同一次 HT 运行的自动上屏、恢复场景与空闲证据。宿主和辅助程序都需带有构建写入的资格，生产锁可以独立关闭。报告保存实测 macOS 版本，获资格的构建将它写入辅助包的 `HaoGouGuardValidationOS` 供排查。构建和运行时均不比较系统版本。

资格指纹使用 `work/build_input_source_guard.py` 的显式清单。下表文件均在 `work/`，共同前缀为 `input_source_guard_`。

| 文件（省略共同前缀） | 影响换回的职责 |
|---|---|
| `input.h`、`input.mm` | 声明输入进程接入接口；监听启动及停用，读取开关，按资格和节流条件拉起辅助程序 |
| `launch.swift` | 识别后台启动与等待本地请求的命令 |
| `production_main.swift` | 服务启动、暂停、停止及进程退出条件 |
| `production_context.swift` | 验证宿主、目标源、双端资格及运行配置来源 |
| `policy.swift` | 配置校验、排除、频率限制、让步与恢复条件 |
| `coordinator.swift` | 焦点补读、恢复排队、取消及切换前复核 |
| `mac.swift` | 查询焦点及输入源，向系统实际请求切换 |
| `service.swift` | 运行时事件订阅、暂停、配置重载及资源回收 |
| `storage.swift` | 安全读取和保存运行时使用的开关与排除名单 |
| `platform.h`、`platform.m` | 声明并调用服务启动所需的系统沙盒接口 |

专供前台取证的 Swift 条件块与资源采样代码不参与资格计算。取证工具另留编译输入和 HT 程序包的校验值，供会话复用时核对。构建脚本、网络审查、设置界面、备份、统计、字数弹窗和皮肤等资源均在资格清单之外。

```sh
make build
make verify
make verify-input-guard
```

`make verify` 使用合成资料，覆盖策略、异步调度、设置保存、沙盒和进程退出，不登记或选择输入源。旧窗口检查使用后台 AppKit。新设置通信专项从真正受沙盒保护的 HT 设置进程后台启动内嵌辅助程序，核对冷启动拉取、主动推送、名单落盘及退出重开。暂停与继续另用 HT 专用的就绪夹具驱动实际暂停方法，不登记输入源、不请求辅助功能授权。测试里的模拟就绪回调不等于实际中文恢复。

`python3 work/run_input_source_guard_ui.py` 是另行执行的真实设置窗口检查：只打开隔离副本的辅助设置窗口，在内屏检查显示、关闭和进程回收，不登记输入法、不选择输入源、不发送按键。该检查不替代自动恢复及中文上屏验收。

`python3 work/run_input_source_guard_launch_tests.py` 补验真正的按钮启动链路，保持父设置进程的沙盒，通过 NSWorkspace 实际拉起独立辅助进程，核对空参数启动、本地窗口确认及内屏显示。它只用于界面启动，不能替代中文输入验收。加上 `--picker-mode select` 会在选择器中选中合成应用并确认，核对名单保存及列表刷新；不修改正式排除名单。

后台预检查：

```sh
PYTHONDONTWRITEBYTECODE=1 python3 work/run_input_source_guard_tests.py --new-session
```

报告在 `work/build/input-source-guard/verification.json`。真实输入源不可用时，不显示验收窗口、不发送按键；不得用正式输入源或个人词库代替。

自动恢复的隔离取证入口为 `make accept-input-guard`。工具优先复用最近一个控制进程已结束、运行时指纹、工具输入和取证身份均匹配的前台 HT 会话。也可用 `SESSION=/绝对路径/HTxxx` 指定会话。预检、客户端刷新和完整取证共用开发清理锁，从选择会话到进程回收只允许一次运行。普通应用和排除应用两个测试客户端各自保留会话专属身份。正式输入源保持正在运行时，先在正式设置中手动暂停，取证结束或中断后恢复原状态。

取证辅助程序的固定标识为 `dev.haogou.ht.guardfrontend`，显示名称为“好狗输入源保持取证（HT）”。新会话和重建副本使用同一张 `HaoGou Local Signing` 证书，沿用首次授权。会话归属由辅助包中的 HT 编号、取证数据目录和目标输入源共同确定。每次预检都按当前会话的完整路径后台启动辅助程序，由程序自身检查实际权限。缺权限时返回 `pending_accessibility`（L1），不弹授权请求、不登记或选择输入源、不显示窗口、不发按键。`make accept-input-guard PENDING_ONLY=1` 只做预检。

首次授权时，按报告的 `authorization.path` 在“系统设置 → 隐私与安全性 → 辅助功能”添加该会话的 `HaoGouInput.app/Contents/Helpers/HaoGouGuardFrontend.app`，用 `authorization.name` 核对名称。授权后执行 `resume_command` 续跑。仅客户端源码变动可用 `work/run_input_source_guard_frontend.py --session … --refresh-clients` 刷新客户端，其余编译输入变动须准备新会话。开发清理核对固定身份副本的会话归属，按路径撤销应用登记，并保留供下次会话沿用的辅助功能授权。旧版辅助程序的会话专属权限随会话清理。开发清理默认保留最近两份会话，续跑命令使用 `DEV_RUN=` 保留待续会话。清理步骤见[安装与清理](../development/install-and-cleanup.md#开发产物保留与清理)。

权限和测试源就绪后，工具在内屏打开普通应用测试输入框，先建立 HT 输入上下文，再启动实际 `GuardRuntime`。先在 HT 输入源下空闲至少 60 秒，核对辅助程序焦点查询和应用通知订阅次数均为 0；记录同进程 CPU 时间增量及起止 `phys_footprint` 字节数，资源读取失败或期间离开 HT 均不能通过。计数仅在进程内存中维护，CPU 与内存仅由取证入口采集，无常驻诊断落盘。CPU 秒数来自 `getrusage(RUSAGE_SELF)` 的用户态与内核态时间，内存来自 `proc_pid_rusage` 的 `ri_phys_footprint`；采样包含取证控制定时器的开销，正式程序没有此采样定时器。随后把输入源切成 ABC，观察辅助程序自动恢复为 HT，0.8 秒后确认仍为 HT；恢复之后不强设输入上下文。在初次恢复的空白测试框内，客户端确认内屏窗口有焦点、第一响应者为该文本框、当前活动输入上下文属于该框，且上下文及系统输入源均为本次 HT。随后将七对虚拟键码（`meiguo` 和空格）投入本进程事件队列，每次投递均复核焦点与来源。只有上屏文字严格等于“美国”且没有组字标记才继续。随后检查同一输入框再次切 ABC 会让步、切到排除应用保持 ABC、回到原输入框仍让步，以及持续为 ABC 时换到普通应用的新输入框后再次恢复。新框再次恢复时也核对该框的活动输入上下文。

后台安全输入一项由排除客户端持有安全输入，并把焦点交回同次运行的普通客户端。在普通新框等过同框让步期后主动切到 ABC。取证将辅助程序的 `TISSelectInputSource` 成功记录与客户端从 ABC 到 HT 的时间区间、前台 PID、后台占用 PID 配对，并在恢复 0.8 秒后核对客户端系统源和该框的活动输入上下文均为 HT。占用进程确认释放后再继续。此项自动检查只证明换回，期间不投递按键。

后台占用时的中文上屏依据为独立的正式环境实体键盘记录 `secure-realkey-result.log`（2026-12-06，SHA-256 `b9eaaa5afa940256253098bca7c0a70091bc311a021abcf1d52a18d963a6ccc2`）。Chrome 在后台持有安全输入时，程序选回好狗，系统返回 0。实体键盘输入 `meiguo` 和空格后，客户端记录“美国”、组字结束，安全输入仍开启。资格汇总注明此证据的来源；普通场景的中文上屏仍须本轮 HT 客户端自动实测。

最后用仅允许罗马字输入源的输入框模拟时钟数字框。先观察系统强制切到 ABC，并记录框内输入源变化。如果辅助程序已换回 HT，测试客户端在受限框内再次选择 ABC，模拟控件再次要求英文。确认 ABC 保持 0.8 秒、焦点仍在该框，记录离框前的实际源，再换到普通新框。只有辅助程序在此次离框与观察到恢复之间成功切换、且新框的系统源和活动输入上下文在 0.8 秒后均为 HT，这一项才通过。

需要与实体键盘对照时，可用 `make accept-input-guard DEV_RUN= MANUAL=1 SESSION=…`。测试窗口在回车后切 ABC，记录换回后的手动输入。每次手动运行替换 `work/build/input-source-guard/manual-chinese-verification.json`，此手动模式的结果单独保存，不能替代自动流程的通过条件。

只有 `HAOGOU_GUARD_FRONTEND` 取证构建包含内部追踪：记录焦点读取结果、失败阶段及 AX 状态码、角色与焦点种类、策略变化、补读安排和取消、恢复请求、执行前复核及 `TISSelectInputSource` 状态码。记录不包含文字、选区或按键；详细事件在内存中最多保留 512 条，超过后继续累计汇总并标记丢弃条数。正常结束先等待已开始的查询收尾，再写 `guard-frontend/trace.json`；权限预检也写当前运行的追踪。`verification.json` 的 `guard_trace` 保存同次运行的计数与完整追踪路径，旧运行的记录不会混入；正式构建不编入记录器及落盘入口。

会话报告和权限证据放在 HT 数据根目录的 `guard-frontend/`，构建器读取的汇总为 `work/build/input-source-guard/frontend-verification.json`。只有正式取证流程的全部前台观测通过，且运行时指纹、测试工具输入及会话程序包前后一致，才写入通过字段（L2）。自动取证失败或待授权会替换资格汇总；单独预检、诊断和人工记录仅写自身结果。取证构建以专用编译标记把 AX 查询和恢复限定在本会话两个合成客户端内，生产构建不包含这层限制；60 秒空闲检查失焦或输入源改变即中断。结束时停止本次辅助程序及测试客户端；仅在仍由测试控制的输入源与焦点上恢复原状态，不覆盖用户后续选择。

正式环境观察项目见[验收清单的“输入源保持”一节](../development/acceptance-checklist.md#输入源保持)，开放与重新锁定的条件按 [D8](decisions.md#d8-输入源保持在真实验收前锁住) 执行。正式安装替换须单独明确授权。本取证入口不修改正式资格、正式安装或生产开关。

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
