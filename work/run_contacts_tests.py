import json

import project
from test_session import TestSession, sign

ROOT = project.ROOT
SESSION = TestSession()
TEST, APP, SOURCE = SESSION.root, SESSION.app, project.APP
NAMESPACE, PROFILE = SESSION.namespace, SESSION.profile


def patch_test_namespace(path):
    return SESSION.patch(path)


def prepare():
    SESSION.prepare()
    SESSION.compile_probe("engine-contacts-probe.dylib", ["contacts_probe.mm", "engine_probe.mm"])
    SESSION.compile_probe("settings-probe.dylib", ["contacts_probe.mm", "preferences_ui_probe.mm"], preferences=True)


def phase(name, train=False, settings=False):
    paths = {"contacts": TEST / (name + "-contacts.json"), "secondary": TEST / (name + ("-ui.json" if settings else "-engine.json"))}
    environment = {"SGOFF_CONTACTS_REPORT": str(paths["contacts"])}
    if settings:
        environment.update(HAOGOU_NEW_SETTINGS="0", SGOFF_CONTACTS_PREFS="1", SGOFF_UI_TEST_REPORT=str(paths["secondary"]), SGOFF_SETTINGS_TAB="1")
    else:
        environment["SGOFF_TEST_REPORT"] = str(paths["secondary"])
        if train: environment["SGOFF_TRAIN_LEARNING"] = "1"
    contact, secondary = SESSION.launch(list(paths.values()),
        probe=TEST / ("settings-probe.dylib" if settings else "engine-contacts-probe.dylib"),
        preferences=settings, environment=environment,
        ready=lambda results: not settings or len(results[1]) == 4)
    if not contact.get("passed"): raise RuntimeError(name + " contacts check failed")
    if settings:
        assert len(secondary) == 4 and all(not page["unexpected_remote_labels"] for page in secondary)
        summary = {"contacts_passed": True, "settings_pages_checked": 4, "address_book_calls": contact["address_book_calls_after_legacy_paths"]}
    else:
        assert secondary["status"] == "completed" and ("/" + NAMESPACE + "/") in secondary["configuration_path"]
        assert all(case["accepted"] and case["selected"] and case["candidate_count"] > 0 for case in secondary["cases"])
        assert secondary["cases"][0]["committed"] == ("你好" if train else "倪浩") and secondary["cases"][1]["committed"] == "中国"
        assert secondary["learning_rank_after"] == 0 and secondary["inet_connect_attempts"] == 0
        if train: assert secondary["learning_successful_lessons"] == 30 and secondary["learning_rank_before"] > 0
        else: assert secondary["learning_rank_before"] == 0
        summary = {"contacts_passed": True, "conversion_passed": True, "learning_rank_before": secondary["learning_rank_before"],
                   "learning_rank_after": secondary["learning_rank_after"], "address_book_calls": contact["address_book_calls_after_legacy_paths"], "network_connect_calls": secondary["inet_connect_attempts"]}
    print(json.dumps({"phase": name, **summary}), flush=True)
    return summary


if __name__ == "__main__":
    prepare()
    isolation = SESSION.check_isolation()
    results = {"isolation": isolation, "training": phase("training", train=True), "restart": phase("restart"), "settings": phase("settings", settings=True)}
    (TEST / "summary.json").write_text(json.dumps(results, indent=2))
