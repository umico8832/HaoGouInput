# HaoGouInput · 好狗输入法

基于搜狗输入法 Mac 版 6.25.1 的离线精简版拼音输入法，由个人维护，不是搜狗官方产品。需要 Apple Silicon 和 macOS 27 或更新版本。

## 下载和安装

到 [Releases](https://github.com/umico8832/HaoGouInput/releases) 下载 `HaoGouInput-<版本>-arm64.pkg`。安装包没有苹果开发者签名，第一次打开要到“系统设置 → 隐私与安全性”点“仍要打开”。安装、启用、输入源保持、导入搜狗词库、备份和卸载的步骤见[使用说明](docs/user/README.md)。

## 有什么

原输入引擎、候选框和内置词库以二进制保留，拼音解析、候选排序和学习算法都沿用原版。自编部分负责：

- 完全离线：联网、账号、云候选、皮肤商城、上传和监测入口全部关闭，联网用的 4 个原版库已移除；
- 精简：去掉语音、手写、表情、文字识别、皮肤管理和后台助手等组件；
- 重新设计的设置窗口，跟随系统浅色深色；
- 输入源保持：被切成 ABC 时自动换回好狗；
- 本地字数统计与按年的输入活动热力图；
- 用户数据（词库、学习、短语、设置、统计）的备份与恢复，导入搜狗中文用户词库；
- 安装包；卸载时退出好狗，把程序拖进废纸篓即可。

本仓库只有自编代码、构建与验收工具、文档和图标素材，不含原版程序、安装包和任何个人数据。引擎仍是二进制，本项目没有搜狗原始源码。

版本以 `work/project.json` 为准；当前进度、验收缺口和下一步见[项目状态](docs/project/status.md)。

## 资源占用

| 指标 | 好狗 | 原版搜狗 6.25.1 |
| --- | ---: | ---: |
| 程序体积 | 185.3 MiB（1.0.0） | 521.6 MiB |
| 平均内存 | 144 MiB（0.5.17） | 231 MiB |

体积是程序包内常规文件的逻辑大小。内存是 2026-10-27 同机同时段后台观察 10 分钟的平均值，当时好狗为 0.5.17；连续输入压测没有做。完整记录见[性能观察](docs/research/performance-observation-2026-10-27.md)。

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
