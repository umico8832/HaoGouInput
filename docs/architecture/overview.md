# 系统概览

## 组件与启动

构建入口是 `work/build_offline.py`，从锁定的原版二进制制作 `work/build/SGOffInput.app`；组件表以构建脚本的实际链接与嵌入位置为依据。

| 组件 | 位置与职责 | 构建依据 |
|---|---|---|
| 主输入程序 | 主包 `Contents/MacOS/`，沿用原引擎、候选框和系统输入法接口；注册身份由包元数据提供 | `build_offline.py`、`project.py` |
| 设置程序 | `Contents/SGOffPreference.app`，保留原生设置处理并加载本地设置兼容层；主程序经 `NSWorkspace` 打开 | `build_preferences.py`、`offline_compatibility.mm` |
| `HaoGou.dylib` | 主包 `Contents/Frameworks/`，进程加载时安装离线保护、存储保护、统计与保持客户端 | `build_offline.py`、`offline_compatibility.mm` |
| `HaoGouPrefs.dylib` | 设置包 `Contents/Frameworks/`，链接共享保护和设置、热力图界面实现 | `build_preferences.py` |
| `HaoGouCoreBridge.dylib` | 主包 `Contents/Frameworks/`，提供进程内原引擎接口，由主兼容库链接 | `run_core_adapter_tests.py` 的 `build_bridge`、`input_core_adapter.h/.mm` |
| `HaoGouInputGuard.app` | `Contents/Helpers/` 内的独立进程，执行按应用恢复策略和独立设置窗口 | `build_input_source_guard.py`、`input_source_guard_*.swift` |
| `HaoGouBackup.app` | `Contents/Helpers/` 内的独立进程，执行备份校验、保存与整体恢复 | `build_backup.py`、`backup_*.swift`、`backup_platform.m` |

系统输入法注册信息包含连接名与输入模式。主程序加载兼容库，库初始化建立沙盒和数据锁，再接入本地功能；核心接口保持原线程调用，不建立跨进程引擎服务。设置由 `NSWorkspace` 启动，页面打开消息包含目标设置标识和请求标识，并有确认及超时处理。设置程序的原生初始化与保存由 `preferences_customization.mm` 接入。

保持客户端通过 `NSWorkspace` 启动辅助程序；无参数启动后等待按输入源隔离的设置或运行通知，随机请求标识及确认用于去重。输入进程仅在资格与独立配置允许时请求后台恢复。备份辅助程序同样独立启动，保存、退出协议使用按输入源隔离的定向通知并验证辅助程序身份，数据共享锁和独占锁协调访问。它们均不新增 LaunchAgent；细则见[输入源保持](input-source-guard.md)和[备份与恢复](backup.md)。

## 身份标识

`work/project.json` 是版本、底包版本、主包、输入源、模式、连接名、设置包身份和最低系统版本的配置入口。`work/project.py` 据此解析构建与设置路径，并生成 `work/build/project_runtime.h` 供兼容层编译。正式安装路径由 `project.INSTALL` 固定；显示名使用好狗，内部沿用 SGOff 兼容身份。

辅助程序的正式 Bundle ID 由各自构建器提供，目标输入源写入辅助包元数据；HT 构建改用会话前缀和独立输入源。原生类名、资源索引和方案名按兼容需要保留，不能无差别替换。测试身份规则见[测试与验收](../development/testing.md#测试隔离与-ht-会话)。

## 数据目录与兼容链接

`project.PROFILE` 为 `~/Library/Application Support/HaoGouInput/InputMethod/HaoGouPY`。原引擎仍使用 SGOff 路径逻辑：`~/Library/Application Support/SGOff` 指向 `HaoGouInput`。兼容层和备份程序使用好狗数据根；安装器只替换程序，不执行数据迁移。路径约束可在 `offline_compatibility.mm`、`backup_application.swift` 及 `status.py` 的 `legacy_data_alias_matches` 检查中核对。

统计由 `statistics_storage.mm` 后台写入，设置热力图由 `statistics_heatmap.mm` 展示；保持配置在 `project.PROFILE` 内的独立 `InputSourceGuard` 子目录。数据内容属于个人数据，文档与静态审查不读取。

## work 源码归属

| 源码组 | 职责 |
|---|---|
| `build_*.py`、`project.py/json`、`release.py` | 构建、标识配置、验收与打包 |
| `offline_compatibility.mm`、`offline_network.*`、`*_policy.py`、`network_review.json` | 离线兼容、运行时拒绝、原生补丁及审查策略 |
| `input_core_adapter.*`、`dictionary_save_guard.*`、`core_integrity.py`、`core_capsule.py` | 原引擎对接、保存保护及冻结完整性 |
| `preferences_customization.mm`、`local_settings.*`、`ui_helpers.*`、`statistics_*` | 设置接入、受限设置、窗口辅助与本地统计 |
| `settings_ui_bridge.*`、`settings_ui_spike*`、`settings_inventory_probe.mm` | 重设计桥接与调查实验；产品规格见[设置重设计](../design/settings-redesign.md) |
| `input_source_guard_*`、`backup_*`、`data_access_lock.h` | 保持辅助程序、备份辅助程序与跨进程数据锁 |
| `test_session.py`、`test_isolation.*`、`run_*tests.py`、`*_probe.*` | HT 隔离、探针及专项验收 |
| `app_update.py`、`legacy_update.py`、`deploy.py`、`development_hygiene.py`、`development_retention.py` | 唯一安装事务及受管产物清理 |
| `source_bundle.py`、`import_base_program.py`、`check_docs.py`、`check_commit_message.py` | 源码交付、底包导入与静态规范检查 |

反汇编与符号索引是分析资料，不是原厂源码；必要构建索引留在 `work/`，原始导出归入不入库的 `analysis/`。
