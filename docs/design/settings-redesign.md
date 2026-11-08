# 设置界面重设计

交互原型：[settings-redesign-prototype.html](settings-redesign-prototype.html)（示意数据，支持点击、搜索和缩放）。原型只作布局和视觉参考，与本文冲突时以本文为准。已知差异：

- 输入源保持是把 ABC 恢复为好狗，原型里写反了。
- 快捷键保留固定选项的下拉菜单，不做按键录制。
- 应用规则合并表、自定义短语行内编辑和窗口内 sheet 属于 1.0 之后（见[路线图](../project/roadmap.md)），1.0 先打开原生二级窗口。

技术与保存链路的决定见[重大决定 D7](../architecture/decisions.md#d7-设置重设计appkit-外壳加-swiftui-正文保存走原生链路)。

## 页面与窗口

页面顺序为：通用、拼音与智能、标点与格式、快捷键、应用规则、自定义短语、英文输入法、输入统计、备份与恢复、输入源保持、关于。设置项映射以 `work/settings_ui_bridge.mm` 的 `Entries` 为准。

左侧边栏包含搜索，右侧使用分组表单，设置即时生效。窗口可缩放，最小约 680×460，正文最宽 620 居中；记住大小、位置与页面，固定普通窗口。忽略旧 `LocalWindowPreferences.plist` 的置顶值，保留文件。Touch Bar 控件不展示，原设置值保持。桌面状态栏归“通用 → 输入提示”，开启后才能调不透明度。

输入统计页只展示今日、累计、年度热力图和安装日期。输入源保持的展示与锁定政策见[项目状态](../project/status.md)和[重大决定 D8](../architecture/decisions.md#d8-输入源保持在真实验收前锁住)。二级设置在第一阶段打开原生窗口，后续阶段改为窗口内 sheet。

## 原生控件调查

`work/settings_inventory_probe.mm` 与 `run_settings_inventory.py` 在隔离 HT 会话导出原生页的 ivar、action 和选项。调查结论如下：

- 快捷键是固定选项下拉菜单，界面保留下拉，不做按键录制。
- 双拼方案、模糊音、符号替换、三个 App 清单与短语管理均以按钮打开原生二级窗口。
- 中英文、简繁体和全半角的 action 在菜单项上，桥接发送对应菜单项的 action。

`settings_ui_spike.swift`、`settings_ui_spike_probe.mm` 与 `run_settings_ui_spike.py` 验证 Swift 动态库可在设置进程内经 `dlopen` 创建 SwiftUI 窗口，只依赖系统库，无需附带 Swift 运行库。

## 实现注意事项

桥接层通过隐藏原生控件及其原 action 保存并通知输入进程，找不到控件时标为不可用。原 action 可能依赖 sender 属性或视图层级，逐项核实；无法确认的项保留原控件。每项新旧控件分别操作后比较实际配置，测试只用合成数据。

后台隐藏窗口的 SwiftUI 内容无法可靠使用 `cacheDisplay` 截图；可用 `ImageRenderer`（AppKit 控件支持有限），或按[窗口与焦点](../development/testing.md#窗口与焦点)规则在内屏显示隔离窗口。窗口、页面导航测试随界面结构调整，不能直接沿用旧工具栏与像素断言。
