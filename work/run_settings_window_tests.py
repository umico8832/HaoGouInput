import argparse
import json
import subprocess

from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    probe = session.compile_probe("settings-window-probe.dylib", ["settings_window_probe.mm"], preferences=True)
    results = {}
    for phase in ["window", "restart"]:
        path = session.root / (phase + "-window.json")
        path.unlink(missing_ok=True)
        env = {"HAOGOU_WINDOW_REPORT": str(path), "SGOFF_SETTINGS_TAB": "1"}
        if phase == "restart":
            env["HAOGOU_WINDOW_RESTART"] = "1"
        report = session.launch([path], probe=probe, preferences=True, environment=env)[0]
        if not report.get("passed"):
            raise RuntimeError("Settings window failed: " + json.dumps(report, ensure_ascii=False))
        results[phase] = report
    summary = {"passed": True, "results": results, "session": str(session.root), "personal_data_used": False}
    (session.root / "settings-window-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    try:
        print(json.dumps(run(TestSession.load(args.session) if args.session else None), ensure_ascii=False, indent=2))
    except subprocess.CalledProcessError as error:
        print(error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr)
        raise
