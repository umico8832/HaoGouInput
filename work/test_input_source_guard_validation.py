import json
from pathlib import Path
import tempfile
from unittest.mock import patch

import project
import build_input_source_guard


def run():
    checks = {}
    with tempfile.TemporaryDirectory(prefix="guard-proof-",dir=project.ROOT/"private") as temporary:
        root=Path(temporary).resolve()
        report=root/"build/input-source-guard/frontend-verification.json"
        report.parent.mkdir(parents=True)
        with patch.object(build_input_source_guard.project,"ROOT",root), \
             patch.object(build_input_source_guard,"source_hashes",return_value={"fixture":"known"}), \
             patch.object(build_input_source_guard,"validation_os",return_value="27.0.1"):
            checks["missing_proof_disables_feature"]=not build_input_source_guard.frontend_validated() and not build_input_source_guard.production_validated()
            good={"passed":True,"formal_profile_used":False,"test_source":"dev.ht999t.inputmethod.test.pinyin",
                  "restore_chinese_committed":True,"application_switch_verified":True,
                  "source_hashes":{"fixture":"known"},"macos_version":"27.0.1",
                  "idle":{"passed":True,"source_stayed_target":True,"resources_measured":True,
                          "duration_seconds":60,"focus_queries":0,"application_subscriptions":0,
                          "cpu_seconds":0.01,"phys_footprint_start":1000,"phys_footprint_end":1000}}
            report.write_text(json.dumps(good))
            checks["validator_accepts_matching_synthetic_contract"]=build_input_source_guard.frontend_validated()
            checks["production_follows_release_lock_with_valid_proof"]=build_input_source_guard.production_validated() is build_input_source_guard.PRODUCTION_RESTORE_RELEASED
            with patch.object(build_input_source_guard,"PRODUCTION_RESTORE_RELEASED",False):
                checks["closed_lock_blocks_valid_proof"]=not build_input_source_guard.production_validated()
            for key,value in [("passed",False),("formal_profile_used",True),("test_source","dev.sgoff.inputmethod.sogou.pinyin"),
                              ("restore_chinese_committed",False),("application_switch_verified",False),
                              ("idle",{}),("source_hashes",{}),("macos_version","27.0.2"),("test_source",[] )]:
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
