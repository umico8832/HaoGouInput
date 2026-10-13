# Git 提交规范

本项目采用 [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/) 的结构，并要求普通提交填写范围。

```text
type(scope): 摘要

必要的原因、影响和实际验证结果。
```

类型和范围使用英文小写，摘要默认中文；英文摘要也允许。标题不超过 72 个 Unicode 字符，末尾不留空白，正文与标题之间空一行。摘要说明具体改动，避免“更新一下”“优化代码”等无法判断内容的描述。

| 类型 | 用途 |
| --- | --- |
| feat | 新增或调整功能 |
| fix | 修复缺陷 |
| refactor | 保持行为的代码结构调整 |
| perf | 有依据的性能改进 |
| test | 验收工具或测试 |
| docs | 文档 |
| build | 构建、依赖和打包 |
| ci | 持续集成 |
| style | 不影响行为的代码格式调整 |
| chore | 仓库维护及其他工程配置 |
| revert | 回退修改 |

常用范围包括 `input`、`network`、`ui`、`stats`、`assets`、`build`、`test`、`deploy`、`repo`。可按实际模块增加范围，使用英文小写字母、数字和连字符；跨模块修改按主要目的选择范围。

```text
fix(ui): 修复设置窗口关闭后无法重新打开
feat(network): 禁用云请求和远程配置刷新
test(input): 验证词库学习在重启后保留
chore(repo): 统一 Git 提交格式
```

一次提交围绕一个完整目的组织。复杂修改在正文说明关键原因、影响和实际验证；未执行的检查如实注明，不填充固定长模板。破坏兼容性的变更使用 `type(scope)!: 摘要`，或正文末尾的 `BREAKING CHANGE: 说明`，并交代迁移要求。

Git 自动生成的合并、回退，以及 `fixup!`、`squash!`、`amend!` 消息保留原格式；普通手写提交遵循上述规范。

## 启用与检查

```sh
make git-setup
python3 work/check_commit_message.py <提交信息文件>
```

配置只作用于当前仓库，使用 `.gitmessage.txt` 和 `.githooks/commit-msg`，无需额外依赖。新克隆的仓库需要执行一次 `make git-setup`；Git 不会自动启用仓库中的钩子。安装器检测到已有不同模板或钩子时停止，保留原配置。

钩子检查普通提交的类型、范围、摘要、长度和正文分隔，不判断改动是否正确，也不自动发布版本。已发布的历史提交保留，不因采用本规范改写或强制推送。
