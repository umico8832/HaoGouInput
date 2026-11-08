# 按应用保持输入源

2026-10-23：本机两个入口已安装 0.5.16，修复首次保存应用名单时的目录 URL 校验；详情见 [0.5.16 说明](release-0.5.16.md)。真实恢复验收尚未完成，启用开关仍锁住，不能把后台检查描述为可用的自动恢复功能。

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

以上文件均在 `work/`。辅助程序内嵌于 `Contents/Helpers/HaoGouInputGuard.app`，独立进程运行，不链接原引擎。不新增原生引擎补丁，不改候选、词库学习及统计；原生补丁仍为主程序 182、设置 63 处，保护输入方法 21 个、引擎资源 85 个。

辅助程序使用 `LSUIElement` 代理应用类型，允许明确打开设置时显示窗口；开发用的纯后台命令行程序仍使用 `LSBackgroundOnly`。两个正式入口的辅助包标识分别独立，设置通知按输入源隔离，防止系统复用另一个入口的设置程序。

启用后，输入法启动时可恢复辅助程序；关闭且设置窗口关闭后退出。没有新增 LaunchAgent、登录启动项或持久诊断记录。如果登录后只有 ABC 运行、好狗未启动，辅助程序不会自行启动。后台恢复不显示或激活窗口，显式打开设置的重复请求使用标识去重。

0.5.15 的设置按钮不依赖 NSWorkspace 参数或环境：沙盒启动时这些值可能被系统丢弃。辅助程序无参数启动后等待源内消息；窗口打开后回传绑定请求的确认。六秒内没有启动回调或有效确认即报告失败，空闲辅助程序五秒后退出。重发和旧确认不会再次打开窗口。

配置单独放在好狗数据目录的 `InputSourceGuard/configuration.json`，字段为 `schema`、`enabled`、`applications`、`source`，只保存应用标识。最多 64 项，有大小、类型、归属和链接检查。启用先保存关闭草稿，准备运行成功后再原子提交；失败维持关闭。

焦点查询不取文字、选区、网址或按键。网络、执行子程序、写程序包和启动目录均被沙盒拒绝；正式运行也拒绝读取个人词库、学习及统计，只允许独立配置目录和系统登记所需的程序元数据。仅打开设置时也建立沙盒，失败退出。自定义沙盒接口已被系统标记为弃用，后续系统兼容仍需验收。

## 验收门槛

构建器仅在真实前台报告通过、隔离源符合要求、完整源码哈希与系统版本一致时，才在宿主和辅助程序同时标记可启用。当前为 false，无强制放行参数。

```sh
make build
make verify
make verify-input-guard
```

`make verify` 使用合成资料，覆盖策略、异步调度、设置保存、沙盒和进程退出，不登记或选择输入源。窗口检查使用后台 AppKit；启动请求由隔离程序捕获。测试里的模拟就绪回调不等于实际中文恢复。

`python3 work/run_input_source_guard_ui.py` 是另行执行的真实设置窗口检查：只打开隔离副本的辅助设置窗口，在内屏检查显示、关闭和进程回收，不登记输入法、不选择输入源、不发送按键。已在本机执行通过；它不能替代自动恢复及中文上屏验收。

`python3 work/run_input_source_guard_launch_tests.py` 补验真正的按钮启动链路，保持父设置进程的沙盒，通过 NSWorkspace 实际拉起独立辅助进程，核对空参数启动、本地窗口确认及内屏显示。它只用于界面启动，不能替代中文输入验收。加上 `--picker-mode select` 会在选择器中选中合成应用并确认，核对名单保存及列表刷新；不添加正式白名单。

显式前台预检查：

```sh
PYTHONDONTWRITEBYTECODE=1 python3 work/run_input_source_guard_tests.py --new-session
```

报告在 `work/build/input-source-guard/verification.json`。真实输入源不可用时，不显示验收窗口、不发送按键；不得用正式输入源或个人词库代替。

## 当前阻碍与限制

前台测试使用标准目录的 `HaoGouTestHTxxx.app` 临时副本，独立标识含 `.inputmethod.test`，记录 schema 2。原生程序的输入源、包名及连接常量逐项改为会话值。后台继续使用冻结对接库认识的 schema 1 标识。删除副本前核对归属、哈希、当前源及打开文件。

系统能枚举父输入法和子模式，但当前登录会话中的父输入法仍未启用，实际选择曾返回 -50。测试条目配置修复、菜单缓存刷新、未用布局的临时启停和隔离服务启动均未解决；试验已撤回，原有输入源及布局状态恢复。其他项目有相似报告，仍不能据此确认本机完整根因，或保证重启解决。

剩余真实验收：父子源均可启用及选择；恢复后真正中文上屏；选词、连续输入、应用及输入框切换、密码框、权限变化和睡眠恢复。用户已要求安装开关锁住的候选版，验收完成前仍不开放自动保持。

`TISSelectInputSource` 是同步系统调用，已发出后不能撤回。独立进程隔离辅助查询自身的问题，切换仍会触发原输入法激活与停用；选择执行期间关闭的行为尚待前台验证，不能保证客户端绝无卡顿。部分应用缺少焦点通知，可能要等下次应用或输入源事件才重新判断。

## 参考资料

- [Input Source Pro](https://github.com/runjuu/InputSourcePro/tree/2.13.2)：参考事件取消和兼容边界，不采用临时激活窗口或模拟快捷键。
- [其焦点观察修复](https://github.com/runjuu/InputSourcePro/pull/144)：参考失效进程、观察者及过期结果处理。
- [macism](https://github.com/laishulu/macism)：核对表面选择与实际接管的区别，不使用私有 TSM。
- [小企鹅 macOS 的安全输入处理](https://github.com/fcitx/fcitx5-macos/blob/d31733edee0975619e753350d323757f595b7734/src/controller.swift)：参考受限输入边界。
- [Apple 的 Launch Services 配置说明](https://developer.apple.com/library/archive/documentation/General/Reference/InfoPlistKeyReference/Articles/LaunchServicesKeys.html)：代理应用与纯后台应用的区别。
- [Meltype 的父输入法启用问题](https://github.com/yksr-melt/Meltype/issues/21)、[修复讨论](https://github.com/yksr-melt/Meltype/pull/23)：相似登记现象，其办法未能解除本机阻碍。
