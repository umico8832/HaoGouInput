# 可维护源码工程

这个工程交付全部自编的构建、兼容层、设置、统计、输入源保持、测试和分析源码。输入引擎、原候选窗口和内置词典仍来自本机提供的原始 `SogouInput.app` 二进制；工程没有、也不声称提供该引擎的完整原始源码。

## 准备本机原版程序

构建前需要本机已有与 `work/base_program.json` 相符的 `SogouInput.app`。运行：

```sh
python3 work/import_base_program.py /绝对路径/SogouInput.app
```

导入器只复制这个 `.app` 到 `work/private/backup-6.25.1.11973/`，校验主程序和设置程序的锁定 SHA-256，并写入构建需要的 `verified.json`。它拒绝包外符号链接、父目录重定向、同源目标和已有备份，也不读取或复制词库、学习记录、统计、偏好设置、日志或启动项。

这一步锁定的是两份可执行文件，不能单独证明原版所有资源都相同。后续构建的 `core_integrity.py` 会把产物的 85 个内置引擎资源与导入的程序包逐文件对照。

## 构建与后台验证

需要 macOS 13 或更新版本、Apple Silicon、Command Line Tools 和 Python 3。本轮独立目录构建使用 Python 3.9.6、LIEF 0.17.6 与 Capstone 5.0.9；两个 Python 依赖已固定在 `requirements.txt`。可在自己的 Python 虚拟环境中运行 `python3 -m pip install -r requirements.txt` 准备依赖。导入通过后：

```sh
make build
make verify
```

构建产物是 `work/build/SGOffInput.app`。`make verify` 只使用隔离副本和合成资料；它不会安装、启用或切换正式输入法。系统测试输入源无法启用时，真实键盘上屏、统计增量和跨应用切换会如实保留为待验收。

验收会绑定生产源码、工具源码、构建文件、链接和权限；中途失败会保留未完成标记，阻止旧报告继续用于打包。修复失败原因后重新运行 `make verify` 即可，不应手动删除标记来绕过检查。`make verify-delivery` 可单独检查导入、归档和验收工具的故障保护。

## 源码归档

运行下列命令生成可分发的源码包：

```sh
python3 work/source_bundle.py check
python3 work/source_bundle.py create --output /绝对路径/HaoGouInput-source.tar.gz
```

归档由 `work/source_bundle.py` 的明确 allowlist 决定，包含自编源码、构建和测试依赖、项目文档、图标素材以及必要的符号与逆向索引。归档不包含 `work/private/`、`work/build/`、`outputs/`、Git 元数据、原版二进制、个人数据、凭据或权限辅助源码。包内 `SOURCE-MANIFEST.json` 记录每个文件的 SHA-256 和字节数。

## 当前边界

原核心以二进制形式保留，原候选框、输入算法和 85 个内置引擎资源继续由完整性检查保护。独立引擎 SDK、跨进程引擎服务和候选窗口重写尚未实现。输入源保持功能的自动恢复开关仍受真实中文恢复验收限制；隔离后台验证不替代真实前台验收。

逆向资料说明的是针对锁定二进制的静态分析或隔离验证结果，不是原厂源码。详细范围见 `docs/reverse-engineering-0.5.17.md`、`analysis/engine-0.5.17/REPORT.md` 与 `docs/core-boundary.md`。
