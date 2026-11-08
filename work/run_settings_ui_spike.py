"""验证 SwiftUI 动态库能在隔离的设置进程内加载并渲染（HT 会话，后台，不显示窗口）。"""
import json, subprocess, sys
from test_session import TestSession

def run(dylib):
    session = TestSession().prepare()
    probe = session.compile_probe("ui-spike-probe.dylib", ["settings_ui_spike_probe.mm"], preferences=True)
    report, shot = session.root / "ui-spike.json", session.root / "ui-spike.png"
    result = session.launch([report], probe=probe, preferences=True,
        environment={"HAOGOU_UI_DYLIB": dylib, "HAOGOU_UI_REPORT": str(report), "HAOGOU_UI_SHOT": str(shot), "SGOFF_SETTINGS_TAB": "1"})[0]
    return {"result": result, "shot": str(shot)}

if __name__ == "__main__":
    print(json.dumps(run(sys.argv[1]), ensure_ascii=False, indent=2))
