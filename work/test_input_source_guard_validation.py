import json
from pathlib import Path
import tempfile
from unittest.mock import patch

import project
import build_input_source_guard


def run():
    checks = {}
    covered = build_input_source_guard.source_hashes()
    checks["only_restore_sources_in_fingerprint"] = set(covered) == {
        "input_source_guard_" + name for name in (
            "policy.swift", "coordinator.swift", "mac.swift", "storage.swift", "service.swift", "launch.swift",
            "production_context.swift", "production_main.swift", "platform.h", "platform.m", "input.h", "input.mm")}
    with tempfile.TemporaryDirectory() as temporary:
        runtime = "input_source_guard_coordinator.swift"
        sample = Path(temporary) / runtime
        with patch.object(build_input_source_guard.project, "ROOT", sample.parent), \
             patch.object(build_input_source_guard, "RESTORE_SOURCES", [runtime]):
            def fingerprint(text):
                sample.write_text(text)
                return build_input_source_guard.source_hashes()
            base = fingerprint("live()\n")
            checks["frontend_instrumentation_excluded"] = fingerprint("live()\n#if HAOGOU_GUARD_FRONTEND\ntrace()\n#endif\n") == base
            checks["runtime_change_invalidates"] = fingerprint("changed()\n") != base
            checks["production_else_not_ignored"] = fingerprint("live()\n#if HAOGOU_GUARD_FRONTEND\ntrace()\n#else\nlive2()\n#endif\n") != base
    with tempfile.TemporaryDirectory(prefix="guard-proof-",dir=project.ROOT/"private") as temporary:
        root=Path(temporary).resolve()
        report=root/"build/input-source-guard/frontend-verification.json"
        report.parent.mkdir(parents=True)
        with patch.object(build_input_source_guard.project,"ROOT",root), \
             patch.object(build_input_source_guard,"source_hashes",return_value={"fixture":"known"}), \
             patch.object(build_input_source_guard,"validation_os",return_value="27.0.1"):
            checks["missing_proof_disables_feature"]=not build_input_source_guard.frontend_validated() and not build_input_source_guard.production_validated()
            good={"status":"completed","level":"L2","manual_mode":False,"diagnostic_mode":False,
                  "passed":True,"formal_profile_used":False,"test_source":"dev.ht999t.inputmethod.test.pinyin",
                  "restore_chinese_committed":True,"application_switch_verified":True,
                  "client":{"active_context_source":"dev.ht999t.inputmethod.test.pinyin", "actual_text":"美国",
                            "posted_key_pairs":7, "marked_text":False, "restore_chinese_committed":True},
                  "source_hashes":{"fixture":"known"},"macos_version":"27.0.1",
                  "idle":{"passed":True,"source_stayed_target":True,"resources_measured":True,
                          "duration_seconds":60,"focus_queries":0,"application_subscriptions":0,
                          "cpu_seconds":0.01,"phys_footprint_start":1000,"phys_footprint_end":1000}}
            field = dict(client_source=good["test_source"], active_context_source=good["test_source"], fixture_pid=45, after_restore=5)
            secure = dict(field, holder_pid=44, released=True, before_abc=4)
            good["client"].update(roman_field_forced_abc=True, roman_field_exit_restored=True,
                                  roman_field_exit=dict(field, before_exit=4, source_before_exit="com.apple.keylayout.ABC"))
            good["client"].update(same_field_yielded=True, excluded_abc_preserved=True,
                                  abc_origin_check=dict(field, holder_pid=44, before_initial_abc=1, same_field_abc_at=2,
                                                        yield_observed_until=3.3, outside_abc_at=4, before_return=4.5))
            good["abc_origin_verified"] = True
            good["roman_exit_selection_verified"] = True
            good["client"]["background_secure_input"] = secure
            good["background_secure_selection_verified"] = True
            report.write_text(json.dumps(good))
            checks["validator_accepts_matching_synthetic_contract"]=build_input_source_guard.frontend_validated()
            for sample in [None, dict(secure, client_source="abc"), dict(secure, released=False), dict(secure, holder_pid=45)]:
                report.write_text(json.dumps(dict(good, client=dict(good["client"], background_secure_input=sample))))
                if build_input_source_guard.frontend_validated():
                    raise AssertionError("Incomplete background secure-input evidence qualified")
            report.write_text(json.dumps(dict(good, macos_version="26.9.0")))
            checks["different_system_keeps_valid_proof"]=build_input_source_guard.frontend_validated()
            checks["production_follows_release_lock_with_valid_proof"]=build_input_source_guard.production_validated() is build_input_source_guard.PRODUCTION_RESTORE_RELEASED
            with patch.object(build_input_source_guard,"PRODUCTION_RESTORE_RELEASED",False):
                checks["closed_lock_blocks_valid_proof"]=not build_input_source_guard.production_validated()
            for key,value in [("level","L1"),("status","pending_accessibility"),("manual_mode",True),("diagnostic_mode",True),
                              ("passed",False),("formal_profile_used",True),("test_source","dev.sgoff.inputmethod.sogou.pinyin"),
                              ("restore_chinese_committed",False),("application_switch_verified",False),("background_secure_selection_verified",False),
                              ("roman_exit_selection_verified",False),("abc_origin_verified",False),
                              ("idle",{}),("source_hashes",{}),("client",{}),("test_source",[] )]:
                fixture=dict(good);fixture[key]=value
                report.write_text(json.dumps(fixture))
                checks["invalid_"+key+"_rejected"]=not build_input_source_guard.frontend_validated()
            for key, value in [("focus_queries",1),("application_subscriptions",1),("duration_seconds",59.9),
                               ("source_stayed_target",False),("resources_measured",False),
                               ("cpu_seconds",-1),("cpu_seconds",float("nan")),("phys_footprint_end",0)]:
                fixture=dict(good);fixture["idle"]=dict(good["idle"]);fixture["idle"][key]=value
                report.write_text(json.dumps(fixture))
                checks["invalid_idle_"+key+"_rejected"]=not build_input_source_guard.frontend_validated()
            report.write_text("not json")
            checks["malformed_proof_rejected"]=not build_input_source_guard.frontend_validated()
    if not all(checks.values()):raise RuntimeError("Proof validation guards failed")
    return {"passed":True,"checks":checks,"scope":"validator fixtures only; no production proof created or feature enabled"}
