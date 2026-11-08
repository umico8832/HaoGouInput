"""Exercise save-guard evidence and failure handling without launching an engine."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import release
import run_dictionary_save_guard_tests as guard


class IncompleteSession:
    namespace = "HT999"

    def __init__(self, root):
        self.root = root

    def prepare(self):
        self.root.mkdir()
        (self.root / "session.json").write_text('{"ready":false}')
        raise RuntimeError("synthetic preparation failure")

    def validate(self):
        raise RuntimeError("incomplete synthetic session")


class HarnessTests(unittest.TestCase):
    def run_fixture(self, root, *, prepare_failure=False, changing_tools=False, changing_build=False, unreadable_tools=False):
        snapshots = [{"fixture": "before"}, {"fixture": "after"}]
        tool_effect = ([{"fixture": "before"}, FileNotFoundError("synthetic tool removed")]
                       if unreadable_tools else snapshots if changing_tools else None)
        with patch.object(guard, "program_fingerprint", return_value={"fixture": "same"}), \
             patch.object(guard.core_integrity, "verify_product", return_value={"passed": True}), \
             patch.object(guard.project, "source_hashes", return_value={"fixture": "same"}), \
             patch.object(release, "build_hashes", side_effect=snapshots if changing_build else None,
                          return_value={"fixture": "same"}), \
             patch.object(guard, "tool_hashes", side_effect=tool_effect,
                          return_value={"fixture": "same"}), \
             patch.object(guard, "run_unit_probe", return_value={"passed": True}), \
             patch.object(guard, "SCENARIOS", ("fallback_success",) if prepare_failure else ()), \
             patch.object(guard, "TestSession", return_value=IncompleteSession(root / "session")):
            return guard.run(root / "output")

    def test_preparation_failure_retains_diagnostics(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            result = self.run_fixture(root, prepare_failure=True)
            self.assertFalse(result["passed"])
            self.assertEqual(result["failure"], "synthetic preparation failure")
            self.assertFalse(result["cleanup"][0]["archived"])
            self.assertTrue((root / "session/session.json").exists())
            self.assertTrue((root / "output/HT999-session.json").exists())
            self.assertFalse(json.loads((root / "output/results.json").read_text())["passed"])

    def test_tool_changes_invalidate_the_result(self):
        with tempfile.TemporaryDirectory() as temporary:
            result = self.run_fixture(Path(temporary), changing_tools=True)
            self.assertFalse(result["passed"])
            self.assertFalse(result["tools_unchanged"])
            self.assertEqual(result["tool_hashes"], {"fixture": "before"})

    def test_build_changes_invalidate_the_result(self):
        with tempfile.TemporaryDirectory() as temporary:
            result = self.run_fixture(Path(temporary), changing_build=True)
            self.assertFalse(result["passed"])
            self.assertFalse(result["build_unchanged"])

    def test_hash_failure_still_writes_diagnostics(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            result = self.run_fixture(root, prepare_failure=True, unreadable_tools=True)
            self.assertFalse(result["passed"])
            self.assertEqual(result["failure"], "synthetic preparation failure")
            self.assertEqual(result["verification_errors"][0]["check"], "tools_unchanged")
            self.assertTrue((root / "output/results.json").exists())

    def test_original_failure_survives_a_simultaneous_tool_change(self):
        with tempfile.TemporaryDirectory() as temporary:
            result = self.run_fixture(Path(temporary), prepare_failure=True, changing_tools=True)
            self.assertEqual(result["failure"], "synthetic preparation failure")
            self.assertFalse(result["tools_unchanged"])


if __name__ == "__main__":
    unittest.main()
