import argparse
from pathlib import Path
import re
import subprocess
import sys


TYPES = "feat|fix|refactor|perf|docs|test|build|ci|style|chore|revert"
SUBJECT = re.compile(r"^(?:" + TYPES + r")\([a-z][a-z0-9-]*\)!?: \S.*$")
AUTOMATIC = re.compile(r'^(?:Merge .+|Revert ".+"|(?:fixup|squash|amend)! .+)$')


def validate(message):
    lines = [line for line in message.splitlines() if not line.startswith("#")]
    while lines and not lines[0].strip():
        lines.pop(0)
    if not lines:
        return "提交信息不能为空。"
    title = lines[0]
    if AUTOMATIC.fullmatch(title):
        return None
    if not SUBJECT.fullmatch(title):
        return "标题格式应为 type(scope): 摘要，例如 fix(ui): 修复设置窗口无法重新打开。"
    if len(title) > 72:
        return "标题不能超过 72 个字符；详细说明放到正文。"
    if title != title.rstrip():
        return "标题末尾不能有空白字符。"
    if len(lines) > 1 and lines[1].strip():
        return "标题和正文之间需要空一行。"
    return None


def configure():
    root = Path(__file__).resolve().parent.parent
    actual = Path(subprocess.check_output(["git", "rev-parse", "--show-toplevel"], cwd=root, text=True).strip()).resolve()
    if actual != root:
        raise RuntimeError("提交规范只能配置在本项目仓库中。")
    desired = {"core.hooksPath": ".githooks", "commit.template": ".gitmessage.txt"}
    for key, expected in desired.items():
        result = subprocess.run(["git", "config", "--get", key], cwd=root, text=True, capture_output=True)
        if result.returncode not in (0, 1):
            raise RuntimeError("无法读取 Git 配置。")
        current = result.stdout.strip()
        if current and current != expected and Path(current).expanduser().resolve() != (root / expected).resolve():
            raise RuntimeError("已有不同的 " + key + " 配置；保留原设置，请先处理冲突。")
    hooks = Path(subprocess.check_output(["git", "rev-parse", "--git-path", "hooks"], cwd=root, text=True).strip())
    if not hooks.is_absolute():
        hooks = root / hooks
    if hooks.resolve() != (root / ".githooks").resolve() and hooks.exists():
        if any(path.is_file() and not path.name.endswith(".sample") for path in hooks.iterdir()):
            raise RuntimeError("检测到现有 Git hooks；保留原钩子，请先安排合并。")
    (root / ".githooks/commit-msg").chmod(0o755)
    for key, value in desired.items():
        subprocess.run(["git", "config", "--local", key, value], cwd=root, check=True)
    print("已启用本仓库提交模板和格式检查；全局 Git 配置未修改。")


def main():
    parser = argparse.ArgumentParser(description="检查本项目 Git 提交标题，或启用仓库级提交规范。")
    parser.add_argument("message", type=Path, nargs="?")
    parser.add_argument("--install", action="store_true")
    args = parser.parse_args()
    if args.install:
        if args.message:
            parser.error("--install 不接受提交信息文件")
        configure()
        return
    if args.message is None:
        parser.error("需要提交信息文件，或使用 --install")
    error = validate(args.message.read_text(encoding="utf-8-sig"))
    if error:
        print("提交信息检查失败：" + error, file=sys.stderr)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
