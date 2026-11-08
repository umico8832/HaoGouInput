# 设置界面重设计（进行中，尚未发布）

状态：2026-11-07，第 1 阶段刚开头。设置程序、安装版本和默认界面均未改动，仍是 0.5.26 的旧界面。
交互原型：[settings-redesign-prototype.html](settings-redesign-prototype.html)（示意数据，浏览器打开，可点击、搜索、缩放）。

## 已确定的决定（用户已批准）

- 方向：macOS「系统设置」风格，左侧边栏（带搜索）加右侧分组表单。设置即时生效，无“保存”按钮。
- 技术：AppKit 外壳（`NSSplitViewController`）加 SwiftUI 正文（`Form(.grouped)` 放进 `NSHostingView`）。最低系统 macOS 13。
- 保存链路不改：新界面全部新建，每个设置项通过桥接层操作隐藏的原生控件并发送它原来的 action，由原生代码保存、通知输入进程。不自己读写配置文件（`local_settings` 只支持 4 项，不扩展）。
- 去掉：Touch Bar 设置（本机无 Touch Bar，原设置值不改）、「普通窗口 / 置顶」下拉菜单（窗口固定为普通窗口，记住大小、位置和页面；旧 `LocalWindowPreferences.plist` 读取时忽略置顶值，不删除）。
- 保留：桌面状态栏（放在“通用 → 输入提示”，开启后才能调不透明度）。
- 输入统计页只放今日、累计、年度热力图、安装日期，不加本周或日均。
- 输入源保持仍锁住，页面里标注“待验收”，不得解锁。

## 页面（11 页）

通用、拼音与智能、标点与格式、快捷键、应用规则、自定义短语、英文输入法 | 输入统计、备份与恢复、输入源保持、关于。
旧→新的归属见对话产物 `settings_redesign.md` 第 3 节；映射键见 `work/settings_ui_bridge.mm` 的 `Entries`。
窗口：可缩放，最小约 680×460，正文最宽 620 居中；二级设置（模糊音、双拼方案、符号替换等）第一阶段先以原生窗口打开，之后再改成窗口内 sheet。

## 已完成

- `work/settings_inventory_probe.mm`、`run_settings_inventory.py`：在隔离 HT 会话导出三张原生页的控件清单（ivar、action、选项），不改设置值。清单显示：
  - 键盘页的快捷键全是固定选项的下拉菜单，不能做“按键录制”，新界面保留下拉。
  - 双拼方案、模糊音、符号替换、三个 App 清单、短语管理都是打开原生二级窗口的按钮。
  - 中英文／简繁体／全半角下拉的 action 在菜单项上，发送时要按菜单项的 action 发（桥接层已处理）。
- `work/settings_ui_bridge.h/.mm`：50 项设置的读写桥接，找不到控件时标为不可用。
- `work/preferences_runtime.h` 与 `preferences_customization.mm` 末尾的 `HaoGouPrefs*` 入口：统计视图、主题、打开输入源保持和备份。
- 前提验证（`settings_ui_spike.swift`、`settings_ui_spike_probe.mm`、`run_settings_ui_spike.py`）：Swift 动态库可在被注入的设置进程内 `dlopen` 并创建 SwiftUI 窗口；只依赖系统库，无需随包带 Swift 运行库。

## 已知问题与注意

- 后台（窗口不显示）时 SwiftUI 内容无法用 `cacheDisplay` 截图，得到空图。视觉检查需用 SwiftUI `ImageRenderer`（对 AppKit 控件支持有限），或在内屏短暂显示隔离测试窗口。
- 桥接层只编译过，尚未在运行中验证；`settings_ui_bridge.mm` 还没加入 `build_preferences.py` 和 `test_session.compile_shim` 的源码列表，也没有 Swift 的构建步骤。
- 原生 action 可能读取 sender 的属性或依赖控件在视图层级里的位置，需逐项确认；确认不了的项保留原控件。
- 旧的 `verify-window`、`verify-navigation` 断言针对旧工具栏和像素，换界面时必须重写。

## 下一步

1. `build_preferences.py` 与测试会话：加入 `settings_ui_bridge.mm`，用 `swiftc` 编译 `HaoGouSettingsUI.dylib` 放进设置程序的 `Frameworks`，签名。
2. 写 SwiftUI：侧栏窗口、搜索，以及通用、拼音与智能、标点与格式、快捷键四页。
3. 环境变量开关（如 `HAOGOU_NEW_SETTINGS=1`）先在 HT 会话里并排对比新旧界面，通过后再换为默认。
4. 新测试：对每一项设置，分别操作新控件和原生控件，比较写出的配置是否一致。
5. 第 2 阶段：输入统计、备份与恢复、输入源保持、关于、英文输入法，以及菜单栏统计弹窗的“打开输入统计”深链接。
6. 第 3 阶段：应用规则合并表。第 4 阶段：自定义短语行内编辑，保存链路沿用 `make verify-phrases` 的全部场景。
7. 每个阶段结束执行 `make dev-clean`，需要你本人在真实环境操作一次后才算验收完成。
