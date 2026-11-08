"""Compatibility entry point for the single registered HaoGou installation."""

import argparse
import json
from pathlib import Path

import app_update

INSTALL = app_update.INSTALL
IDENTIFIER = "dev.sgoff.inputmethod.sogou"
SOURCE_ID = IDENTIFIER + ".pinyin"
SETTINGS_ID = "dev.sgoff.SGOffPreference"
SNAPSHOTS = app_update.SNAPSHOTS
replace_contents = app_update.replace_contents
running_pids = app_update.running_pids
ensure_stopped = app_update.ensure_stopped
ensure_not_selected = app_update.ensure_not_selected
verify_identity = app_update.verify_app
apply = app_update.apply_staged
rollback = app_update.rollback


def stage(baseline=None):
    if baseline is not None:
        raise ValueError("Single-target builds need no conversion baseline; use app_update.py stage")
    return app_update.stage()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="兼容旧命令，转交唯一安装目标；不再构建第二份程序。")
    parser.add_argument("action", choices=["stage", "apply", "rollback"])
    parser.add_argument("directory", type=Path, nargs="?")
    parser.add_argument("--baseline", type=Path)
    args = parser.parse_args()
    if args.action == "stage": result = {"stage_directory": str(stage(args.baseline))}
    elif args.directory is None: parser.error("apply and rollback require a managed directory")
    elif args.action == "apply": result = apply(args.directory)
    else: result = rollback(args.directory)
    print(json.dumps(result, ensure_ascii=False, indent=2))
