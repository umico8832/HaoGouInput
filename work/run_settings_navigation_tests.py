import argparse
import json

from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Settings navigation regression requires a background test session")
    probe = session.compile_probe("settings-navigation-probe.dylib", ["settings_navigation_probe.mm"], preferences=True)
    results = {}
    for phase, initial in [("statistics_start", "0"), ("common_start", "1")]:
        path = session.root / (phase + "-navigation.json")
        path.unlink(missing_ok=True)
        report = session.launch([path], probe=probe, preferences=True, environment={
            "HAOGOU_NAVIGATION_REPORT": str(path), "SGOFF_SETTINGS_TAB": initial,
        })[0]
        if not report.get("passed"):
            raise RuntimeError("Settings navigation failed: " + json.dumps(report, ensure_ascii=False))
        results[phase] = report
    summary = {"passed": True, "results": results, "session": str(session.root), "personal_data_used": False,
               "interaction": "actual toolbar target/action dispatched in background; no physical mouse clicks"}
    (session.root / "settings-navigation-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--session")
    args = parser.parse_args()
    print(json.dumps(run(TestSession.load(args.session) if args.session else None), ensure_ascii=False, indent=2))
