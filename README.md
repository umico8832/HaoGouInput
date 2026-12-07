# HaoGouInput · 好狗输入法

基于搜狗 Mac 6.25.1.11973 的个人离线精简版拼音输入法，需要 Apple Silicon 和 macOS 27 或更新版本。

原输入引擎、候选框和内置词库以二进制保留，拼音解析、候选排序和学习算法都沿用原版。自编部分负责：

- 完全离线：联网、账号、云候选、皮肤商城、上传和监测入口全部关闭；
- 精简：去掉语音、手写、通讯录、同步等组件；
- 设置界面调整、深浅两种主题；
- 本地字数统计与按年的输入活动热力图；
- 用户数据（词库、学习、短语、设置、统计）的备份与恢复。

本仓库只有自编代码、构建与验收工具、文档和图标素材，不含原版程序、安装包和任何个人数据。引擎仍是二进制，本项目没有搜狗原始源码。

版本以 `work/project.json` 为准；当前进度、验收缺口和下一步见[项目状态](docs/project/status.md)。

## 资源占用

2026-10-27 同机后台观察 10 分钟（好狗 0.5.17 对比原版）：

| 指标 | 好狗 | 原版搜狗 |
| --- | ---: | ---: |
| 平均内存 | 144 MiB | 231 MiB |
| 程序体积 | 182 MiB | 522 MiB |

连续输入压测没有做。完整记录见[性能观察](docs/research/performance-observation-2026-10-27.md)。

## 构建

需要 macOS 27 或更新版本、Apple Silicon、Command Line Tools 和 Python 3，Python 依赖固定在 `requirements.txt`。

```sh
python3 -m pip install -r requirements.txt
python3 work/import_base_program.py /绝对路径/SogouInput.app   # 导入锁定版本的原版程序，只复制程序本体
make build     # 构建并签名，产物为 work/build/SGOffInput.app
make verify    # 在隔离副本上做完整后台回归，不安装、不切换输入法
```

导入的原版程序必须与 `work/base_program.json` 锁定的哈希一致。详见[源码工程](docs/development/source-project.md)。

## 更新与回退

下面的命令只用于更新本机已有的正式安装。首次安装用 `make installer-package` 产出的安装包，使用方法见[使用说明](docs/user/README.md)。

```sh
make upgrade-plan                                              # 只显示计划
make upgrade                                                   # 更新正式安装，保留一份已校验的回退
make rollback BACKUP=work/private/installation-updates/<快照目录>   # 回退程序，不动个人数据
```

正式安装位置是 `/Library/Input Methods/SGOffInput.app`，个人数据在 `~/Library/Application Support/HaoGouInput/`。原版搜狗可以并存，互不影响。详见[安装与清理](docs/development/install-and-cleanup.md)。

## 目录

| 位置 | 内容 | 入库 |
| --- | --- | --- |
| `work/` | 自编源码、构建脚本、测试与验收工具 | 是 |
| `work/private/` | 原版备份、回退快照、测试会话 | 否 |
| `work/build/` | 构建产物 | 否 |
| `docs/` | 项目文档，入口是[文档中心](docs/index.md) | 是 |
| `analysis/` | 逆向原始资料 | 否 |
| `outputs/` | 本机验收报告和安装包 | 否 |

## 开发

- 文档入口：[文档中心](docs/index.md)；Agent 入口：[AGENTS.md](AGENTS.md)。
- 测试与验收分级：[测试与验收](docs/development/testing.md)。
- 提交规范与同步范围：[Git 规则](docs/development/git-rules.md)。新克隆后运行 `make git-setup` 启用提交检查。
- 版本经过：[版本里程碑](docs/project/history.md)。
