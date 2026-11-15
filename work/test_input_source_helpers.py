import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
from unittest.mock import patch

import project
import test_input_source
from app_update import inventory


def run():
    checks = {}
    with tempfile.TemporaryDirectory(prefix="input-guard-tooling-", dir=project.ROOT / "private") as temporary:
        root = Path(temporary)
        app = root / "HaoGouTestHT999.app"
        session = SimpleNamespace(root=root, source_id="dev.ht999t.inputmethod.test.pinyin")
        marker = root / "registration-copy.json"
        def fixture():
            (app / "Contents").mkdir(parents=True, exist_ok=True)
            (app / "Contents/program").write_text("synthetic program fixture")
            marker.write_text(json.dumps({"path": str(app), "hashes": inventory(app)}))
        with patch.object(test_input_source, "registration_path", return_value=app), \
             patch.object(test_input_source, "current_source", return_value="com.apple.keylayout.ABC") as current, \
             patch.object(test_input_source.subprocess, "run", return_value=SimpleNamespace(returncode=1, stdout="")) as command:
            fixture()
            marker.unlink()
            result = test_input_source.remove_registration_copy(session)
            checks["unowned_bundle_retained"] = not result["removed"] and app.is_dir()
            fixture()
            (app / "Contents/program").write_text("modified fixture")
            result = test_input_source.remove_registration_copy(session)
            checks["modified_bundle_retained"] = not result["removed"] and app.is_dir()
            fixture()
            current.return_value = session.source_id
            result = test_input_source.remove_registration_copy(session)
            checks["selected_bundle_retained"] = not result["removed"] and app.is_dir()
            current.return_value = "com.apple.keylayout.ABC"
            command.return_value = SimpleNamespace(returncode=0, stdout="n" + str(app / "Contents/program") + "\n")
            result = test_input_source.remove_registration_copy(session)
            checks["open_bundle_retained"] = not result["removed"] and app.is_dir()
            command.side_effect = subprocess.TimeoutExpired("lsof", 5)
            result = test_input_source.remove_registration_copy(session)
            checks["timed_out_check_retains_bundle"] = not result["removed"] and app.is_dir()
            command.side_effect = None
            command.return_value = SimpleNamespace(returncode=1, stdout="")
            result = test_input_source.remove_registration_copy(session)
            checks["verified_closed_fixture_trashed"] = result["removed"] and command.call_args.args[0] == ["/usr/bin/trash", str(app)] and marker.exists()
            app.rename(root / "trashed-fixture")
            other = root / "unrelated"
            other.mkdir()
            app.symlink_to(other, target_is_directory=True)
            result = test_input_source.remove_registration_copy(session)
            checks["redirected_bundle_retained"] = not result["removed"] and app.is_symlink() and other.is_dir()
    if not all(checks.values()): raise RuntimeError("Input source cleanup safety checks failed: " + json.dumps(checks))
    return {"passed": True, "checks": checks, "real_input_sources_modified": False}


if __name__ == "__main__": print(json.dumps(run(), indent=2))
