"""在隔离 HT 会话中导出原生设置页的控件清单（不改设置值，不读个人数据）。"""
import argparse
import json

from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    probe = session.compile_probe("settings-inventory-probe.dylib", ["settings_inventory_probe.mm"], preferences=True)
    path = session.root / "settings-inventory.json"
    path.unlink(missing_ok=True)
    report = session.launch([path], probe=probe, preferences=True, environment={"HAOGOU_INVENTORY_REPORT": str(path), "SGOFF_SETTINGS_TAB": "1"})[0]
    if not report.get("passed"):
        raise RuntimeError("Inventory failed: " + json.dumps(report, ensure_ascii=False)[:2000])
    return {"passed": True, "report": str(path), "session": str(session.root)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else None), ensure_ascii=False, indent=2))
