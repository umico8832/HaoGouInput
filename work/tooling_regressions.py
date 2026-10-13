import json
from pathlib import Path
import tempfile
import shutil

from app_update import inventory, replace_program
from legacy_update import replace_contents


def main():
    results = {}
    with tempfile.TemporaryDirectory(prefix="haogou-transaction-") as directory:
        root = Path(directory)
        live, source, profile = root / "HaoGouInput.app", root / "source.app", root / "profile"
        for p in [live, source, profile]: p.mkdir()
        (live / "program").write_text("old program")
        (source / "program").write_text("new program")
        (profile / "synthetic-learning").write_text("preserve current learning")
        original, data = inventory(live), inventory(profile)
        def fail_after_swap(path):
            if path == live and (path / "program").read_text() == "new program":
                raise RuntimeError("Injected post-install verification failure")
        try: replace_program(live, source, root / "failed-backup", fail_after_swap)
        except RuntimeError: pass
        else: raise AssertionError("Injected verification failure was not reported")
        results["failed_update_restores_old_program"] = inventory(live) == original
        results["failed_update_preserves_learning"] = inventory(profile) == data
        replace_program(live, source, root / "good-backup", lambda p: None)
        results["successful_update_matches_new_program"] = inventory(live) == inventory(source)
        results["successful_update_preserves_learning"] = inventory(profile) == data
        (profile / "synthetic-learning").write_text("new learning after the program upgrade")
        newer_learning=inventory(profile)
        replace_program(live, root / "good-backup/previous.app", root / "rollback-backup", lambda p: None)
        results["program_rollback_preserves_new_learning"] = inventory(live) == original and inventory(profile) == newer_learning
        try: replace_program(live, live, root / "invalid-backup", lambda p: None)
        except ValueError: results["same_source_and_target_rejected"] = True
        else: results["same_source_and_target_rejected"] = False
        def refuse_busy(): raise RuntimeError("Program became active during staging")
        try: replace_program(live, source, root / "busy-backup", lambda p: None, before_swap=refuse_busy)
        except RuntimeError: results["pre_swap_refusal_preserves_program"] = inventory(live) == original
        else: results["pre_swap_refusal_preserves_program"] = False
        legacy, staged = root / "legacy.app", root / "legacy-stage.app"
        for app in [legacy, staged]:
            (app / "Contents").mkdir(parents=True)
        (legacy / "Contents/program").write_text("old legacy program")
        (staged / "Contents/program").write_text("new legacy program")
        legacy_before, legacy_after = inventory(legacy), inventory(staged)
        def fail_contents(path):
            if path == legacy and (path / "Contents/program").read_text() == "new legacy program":
                raise RuntimeError("Injected contents verification failure")
        try: replace_contents(legacy, staged, root / "legacy-failed", fail_contents)
        except RuntimeError: pass
        else: raise AssertionError("Contents verification failure was not reported")
        results["contents_failure_restores_program_and_learning"] = inventory(legacy) == legacy_before and inventory(profile) == newer_learning
        (staged / "Contents").mkdir()
        (staged / "Contents/program").write_text("new legacy program")
        replace_contents(legacy, staged, root / "legacy-updated", lambda p: None)
        results["contents_success_matches_validated_stage"] = inventory(legacy) == legacy_after and not (staged / "Contents").exists()
        shutil.copytree(root / "legacy-updated/previous.app", root / "legacy-rollback-stage.app")
        replace_contents(legacy, root / "legacy-rollback-stage.app", root / "legacy-rolled-back", lambda p: None)
        results["contents_rollback_preserves_new_learning"] = inventory(legacy) == legacy_before and inventory(profile) == newer_learning
    assert all(results.values())
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
