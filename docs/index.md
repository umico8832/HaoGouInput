# 文档中心

好狗输入法的文档入口。文档随代码一起提交；同一事实只在一处维护，其他地方用链接引用。

## 目录

| 目录 | 内容 | 维护方式 |
|---|---|---|
| `project/` | 当前状态、1.0 路线、版本里程碑 | status 只放当前快照，history 每版一行 |
| `releases/` | 各版本发布说明 | 每个版本系列一份（如 `0.9.md`），小版本在同一份里追加一节；已发布的节只修断链和路径 |
| `acceptance/` | 用户 L3 验收记录 | 每轮一份，由 history.md 对应版本行链接 |
| `architecture/` | 组件、核心边界、离线、重大决定和各功能的设计 | 只写稳定事实和约束 |
| `design/` | 界面规格与原型 | 只写规格，不写进度 |
| `development/` | 协作、测试与验收、安装与清理、Git、源码工程 | 写执行方式 |
| `user/` | 面向使用者的安装、启用、升级和卸载说明 | 只写稳定的使用方法，随功能变化更新；将来作为发布仓库的说明 |
| `research/` | 逆向分析、实验和性能观察 | 写完即归档；被采纳的结论写进 architecture |
| `archive/` | 过期的旧文档 | 只读，不再维护 |

仓库根目录另有 `analysis/`（逆向原始资料）和 `outputs/`（本机验收报告与安装包），两者都不入库。

## 权威来源

| 事实 | 文档 |
|---|---|
| 正式安装版本、构建是否已验证、有效回退命令 | `make status` |
| 进行中的工作、验收缺口、下一步 | [project/status.md](project/status.md) |
| 1.0 的范围与顺序 | [project/roadmap.md](project/roadmap.md) |
| 版本里程碑 | [project/history.md](project/history.md) |
| 组件、身份标识、数据路径 | [architecture/overview.md](architecture/overview.md) |
| 已定的重大取舍 | [architecture/decisions.md](architecture/decisions.md) |
| 原生补丁、冻结边界、对接接口 | [architecture/core-boundary.md](architecture/core-boundary.md) |
| 离线范围与网络审查 | [architecture/offline-network.md](architecture/offline-network.md) |
| 验收分级、测试隔离、make 入口、窗口与焦点 | [development/testing.md](development/testing.md) |
| 1.0 手动验收清单 | [development/acceptance-checklist.md](development/acceptance-checklist.md) |
| 安装、更新、回退、开发产物保留 | [development/install-and-cleanup.md](development/install-and-cleanup.md) |
| Claude 与 Codex 分工、任务单、调用 Codex | [development/collaboration.md](development/collaboration.md) |
| 提交格式与 GitHub 同步范围 | [development/git-rules.md](development/git-rules.md) |
| 面向使用者的安装与使用说明 | [user/README.md](user/README.md) |
| 版本号，主程序与设置程序的系统身份 | `work/project.json`；辅助程序身份见各自构建脚本 |

文档与实现不一致时，以代码和 `work/project.json` 为准，并修正文档。

## 文档维护

- 改文档前先确定这个事实归哪份文档，只改那一份，其他位置放链接。
- "正在、尚未、待验收"这类进度只写在 status.md；README、architecture 和 development 只写稳定事实。
- status.md 是快照：内容整段替换，不按轮次追加。问题解决后移出；值得长期留的写进 history 或 decisions。
- 发布一个版本时，在该系列的 `releases/<系列>.md` 写一节（新系列新建一份），在 history.md 更新该系列的一行，更新 status.md。不往 AGENTS.md、README 或 status 追加版本经过。
- 版本说明只写发布那一刻的事实（L1、L2、安装结果）。用户的 L3 结果写进 `acceptance/` 的验收记录，并从 history.md 链接，不回填版本说明。
- 版本号、有效回退路径这类安装时生成的信息由 `make status` 给出，status.md 不抄写。
- 版本说明的结构：改了什么、为什么改、验证（标明分级）、已知限制、回退位置。
- 验证结果写明分级（L1、L2、L3，定义见[测试与验收](development/testing.md#验收分级)），不再在每份文档里重复"后台检查不等于真实验收"之类的说明。
- 写长期规则前确认三点：会反复影响后续任务、不重复已有规则、缺了会导致错误决定。一次故障、测试数量、临时办法不写成规则。
- 能由脚本强制的约束写在脚本里，文档只写使用边界和入口；版本号、补丁数量这类机械信息直接查源码和配置，不在文档里维护第二份。
- 改完运行 `python3 work/check_docs.py`，检查链接、导航和体积上限。通过只说明格式合规，不代表内容没有过期。
