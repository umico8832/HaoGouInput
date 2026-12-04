# HaoGouInput Agent 入口

好狗输入法是基于搜狗 Mac 6.25.1.11973 的个人离线精简版。原输入引擎、候选框和词库以二进制保留，自编代码负责补丁、兼容层、设置界面、统计、备份和输入源保持；没有搜狗原始源码。

本文件只放每次任务都适用的底线和读取路由，细则由对应文档唯一维护。

## 底线

- 原版 `/Library/Input Methods/SogouInput.app` 保持不变。唯一正式安装是 `/Library/Input Methods/SGOffInput.app`，只通过 `work/app_update.py` 更新或回退；替换正式安装需要用户明确授权。
- 个人数据（`~/Library/Application Support/HaoGouInput/` 下的词库、学习、统计）不读取、不输出、不复制进测试。`work/private/` 不提交；其中的底包、测试会话和更新事务只由项目工具按任务访问，不手动浏览，早期快照和凭据按个人数据对待。
- 测试只用 `work/test_session.py` 建立的隔离 HT 会话；测试源不可用时记为待验收，不改用正式输入源或正式数据。L3 正式版走查是例外，边界见[验收分级](docs/development/testing.md#验收分级)。
- 原生核心冻结：除已登记补丁外原生指令和内置引擎资源不变，引擎调用留在原线程，不重写候选框和输入算法。
- 保持完全离线：新增或未审查的网络调用不能通过验收。
- 结果按[验收分级](docs/development/testing.md#验收分级)标注；没到 L3 的不说"可用"或"已验收"。输入源保持生产锁的开放条件见 [D8](docs/architecture/decisions.md#d8-输入源保持在真实验收前锁住)。
- 反汇编、符号和反编译资料须标明性质，不当作原厂源码。
- 不自动注销或重启系统，不新增常驻诊断记录、自动监测任务或登录启动项。能后台完成的不激活窗口；前台窗口规则见[窗口与焦点](docs/development/testing.md#窗口与焦点)。
- 只读审查不运行会安装、替换输入法或写用户数据的脚本。
- 这里跟上层不一样：下载大型工具前，先说明用途、来源和大小，得到同意再下载。

## 开始任务

1. 继续开发、接手工作或判断下一步时，读[项目状态](docs/project/status.md)；简单问答和局部修改不必读。
2. 按下表在动作之前读对应文档；已读且没变的不重复读。
3. 历史版本的经过只在需要时查[版本里程碑](docs/project/history.md)。

## 按任务读取

| 触发条件 | 读取 |
|---|---|
| 分派或接手 Claude 与 Codex 之间的工作、调用 Codex | [协作约定](docs/development/collaboration.md) |
| 构建、测试、验收，或判断能不能说"完成" | [测试与验收](docs/development/testing.md) |
| 安装、更新、回退正式程序，或清理开发产物 | [安装与清理](docs/development/install-and-cleanup.md) |
| 改原生补丁、引擎调用、核心资源或线程 | [核心边界](docs/architecture/core-boundary.md) |
| 涉及网络入口或等待调用 | [离线与网络](docs/architecture/offline-network.md) |
| 调整组件、身份标识、数据路径，或想推翻已定做法 | [系统概览](docs/architecture/overview.md)、[重大决定](docs/architecture/decisions.md) |
| 改设置界面 | [设置重设计](docs/design/settings-redesign.md) |
| 改输入源保持或备份恢复 | [输入源保持](docs/architecture/input-source-guard.md)、[备份与恢复](docs/architecture/backup.md) |
| 改文档或本文件 | [文档维护](docs/index.md#文档维护) |
| 提交或同步 GitHub | [Git 规则](docs/development/git-rules.md) |
| 从零构建或制作源码包 | [源码工程](docs/development/source-project.md) |

找不到规则或发现冲突时，按[权威来源](docs/index.md#权威来源)核对并以真实实现为准；需要新授权或改变方向时，按全局分工找该拍板的一方。
