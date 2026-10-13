import argparse
import json
from pathlib import Path

import project
import release
from test_session import TestSession


def compare(baseline):
    results = []
    for source in [baseline, project.APP]:
        session = TestSession().prepare(source=source)
        probe = session.compile_probe("comparison.dylib", ["input_comparison_probe.mm"])
        report = session.root / "comparison.json"
        result = session.launch([report], probe=probe, environment={"HAOGOU_COMPARISON_REPORT": str(report)})[0]
        if not result.get("completed"):
            raise RuntimeError("Synthetic input comparison could not complete")
        results.append(result["cases"])
    equal = results[0] == results[1]
    summary = {"passed": equal, "cases_checked": len(results[0]),
               "scope": "native input snapshots under the same isolated compatibility layer; synthetic profiles only",
               "personal_data_read": False}
    if not equal:
        summary["different_cases"] = [index for index, pair in enumerate(zip(*results)) if pair[0] != pair[1]]
        raise RuntimeError("Native input behavior differs: " + json.dumps(summary))
    report_path = project.ROOT / "build/verification.json"
    verification = json.loads(report_path.read_text())
    if verification["build_hashes"] != release.build_hashes():
        raise RuntimeError("Build changed after verification")
    verification["input_comparison"] = summary
    report_path.write_text(json.dumps(verification, ensure_ascii=False, indent=2) + "\n")
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline", type=Path, required=True)
    args = parser.parse_args()
    print(json.dumps(compare(args.baseline), ensure_ascii=False, indent=2))
