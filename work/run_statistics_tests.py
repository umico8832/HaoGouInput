import json
import subprocess

import project
from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    if session.foreground:
        raise ValueError("Statistics regression requires a background test session")
    session.check_isolation()
    executable = session.root / "statistics-writer-probe"
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-fobjc-arc", "-std=c++17",
                    "-mmacosx-version-min=" + project.CONFIG["minimum_macos"], "-framework", "Foundation",
                    str(project.ROOT / "statistics_writer_probe.mm"), str(project.ROOT / "statistics_storage.mm"),
                    "-o", str(executable)], check=True, capture_output=True)
    subprocess.run([str(executable), str(session.root)], check=True, capture_output=True, timeout=15)
    writer = json.loads((session.root / "statistics-writer.json").read_text())
    probe = session.compile_probe("statistics-persistence-probe.dylib", ["statistics_persistence_probe.mm"],
                                  libraries=[session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"])
    path = session.root / "statistics-persistence.json"
    integration = session.launch([path], probe=probe, environment={"HAOGOU_STATISTICS_REPORT": str(path)})[0]
    if not writer.get("passed") or not integration.get("passed"):
        raise RuntimeError("Statistics regression failed; isolated reports preserved at " + str(session.root))
    result = {"passed": True, "writer": writer, "integration": integration,
              "session": str(session.root), "personal_data_used": False,
              "scope": "background storage and native input composition; no frontend focus or keyboard injection"}
    (session.root / "statistics-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
