import json
from pathlib import Path
import subprocess

import project
from test_session import TestSession, sign


def build_bridge(output):
    output = Path(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["xcrun", "clang++", "-arch", "arm64", "-mmacosx-version-min=" + project.CONFIG["minimum_macos"],
                    "-std=c++17", "-fobjc-arc", "-dynamiclib", "-framework", "Foundation", "-framework", "AppKit",
                    "-install_name", "@rpath/HaoGouCoreBridge.dylib", str(project.ROOT / "input_core_adapter.mm"), str(project.ROOT / "local_settings.mm"),
                    "-o", str(output)], check=True, capture_output=True)
    sign(output)
    return output


def run(source=None, bridge=None):
    session = TestSession().prepare(source=source, bridge=bridge)
    bridge = session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"
    subprocess.run(["codesign", "--verify", "--strict", str(bridge)], check=True, capture_output=True)
    host = session.root / "unsupported-host-probe"
    subprocess.run(["xcrun", "clang", "-arch", "arm64", "-fobjc-arc", "-framework", "Foundation",
                    "-Wl,-needed_library," + str(bridge), "-Wl,-rpath," + str(bridge.parent),
                    str(project.ROOT / "core_adapter_host_probe.m"), "-o", str(host)], check=True, capture_output=True)
    unsupported_host = json.loads(subprocess.check_output([str(host)], text=True))
    isolation = session.check_isolation()
    probe = session.compile_probe("core-adapter-probe.dylib", ["core_adapter_probe.mm"], libraries=[bridge])
    phases = {}
    for phase in ["training", "restart"]:
        report = session.root / ("core-" + phase + ".json")
        environment = {"HAOGOU_CORE_REPORT": str(report)}
        if phase == "restart": environment["HAOGOU_CORE_RESTART"] = "1"
        result = session.launch([report], probe=probe, environment=environment)[0]
        if not result.get("passed"):
            raise RuntimeError("Core adapter " + phase + " failed; diagnostics remain in the isolated test session")
        phases[phase] = result
    return {"passed": True, "isolation_passed": isolation["passed"], **unsupported_host, **phases,
            "scope": "main-thread interface against the native runtime; synthetic isolated profile; no system keyboard events"}


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
