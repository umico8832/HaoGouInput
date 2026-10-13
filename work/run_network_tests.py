import json

from test_session import TestSession


def run(session):
    results = {}
    for name, preferences in [("main", False), ("settings", True)]:
        probe = session.compile_probe("network-" + name + ".dylib", ["network_probe.mm"], preferences=preferences)
        report = session.root / ("network-" + name + ".json")
        report.unlink(missing_ok=True)
        environment = {"HAOGOU_NETWORK_REPORT": str(report)}
        if preferences:
            environment.update(HAOGOU_NETWORK_PREFS="1", SGOFF_SETTINGS_TAB="1")
        result = session.launch([report], probe=probe, preferences=preferences, environment=environment)[0]
        if not result.get("passed"):
            raise RuntimeError("Offline network regression failed: " + name + "; report: " + str(report))
        results[name] = result
        print(json.dumps({"network_phase": name, "passed": True, "completion_calls": result["completion_calls"],
                          "network_task_calls": result["task_factory_calls_after_disabled_paths"]}), flush=True)
    return results


if __name__ == "__main__":
    session = TestSession().prepare()
    print(json.dumps(run(session), ensure_ascii=False, indent=2))
