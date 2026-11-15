import json
import subprocess

import project
from test_session import TestSession
from run_settings_window_tests import settings_library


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
    heatmap=session.root/"statistics-heatmap-probe"
    subprocess.run(["xcrun","clang++","-arch","arm64","-fobjc-arc","-std=c++17","-mmacosx-version-min="+project.CONFIG["minimum_macos"],"-framework","AppKit",
                    str(project.ROOT/"statistics_heatmap_probe.mm"),str(project.ROOT/"statistics_heatmap.mm"),str(project.ROOT/"statistics_storage.mm"),"-o",str(heatmap)],check=True,capture_output=True)
    subprocess.run([str(heatmap),str(session.root)],check=True,capture_output=True,timeout=15)
    calendar=json.loads((session.root/"statistics-heatmap.json").read_text())
    writer = json.loads((session.root / "statistics-writer.json").read_text())
    probe = session.compile_probe("statistics-persistence-probe.dylib", ["statistics_persistence_probe.mm"],
                                  libraries=[session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"])
    path = session.root / "statistics-persistence.json"
    integration = session.launch([path], probe=probe, environment={"HAOGOU_STATISTICS_REPORT": str(path)})[0]
    page_probe=session.compile_probe("statistics-page-probe.dylib",["statistics_page_probe.mm"],preferences=True)
    page_report=session.root/"statistics-page.json"
    pages={}
    for interface,flag in [("new","1"),("legacy","0")]:
        page_report.unlink(missing_ok=True)
        environment = {"HAOGOU_NEW_SETTINGS": flag, "SGOFF_SETTINGS_TAB": "0", "HAOGOU_STATISTICS_PAGE_ROOT": str(session.root)}
        if interface == "new":
            environment.update(HAOGOU_SEMANTIC_PROBE="1", HAOGOU_SEMANTIC_REPORT=str(page_report), HAOGOU_STATISTICS_SOURCE=session.source_id)
            with settings_library(session, semantic=True):
                page = session.launch([page_report], probe=page_probe, preferences=True, environment=environment)[0]
        else:
            page = session.launch([page_report], probe=page_probe, preferences=True, environment=environment)[0]
        if not page.get("passed") or page.get("interface")!=interface:
            raise RuntimeError("Statistics page regression failed: "+json.dumps(page))
        pages[interface]=page
    if not writer.get("passed") or not integration.get("passed") or not calendar.get("passed"):
        raise RuntimeError("Statistics regression failed; isolated reports preserved at " + str(session.root))
    result = {"passed": True, "level":"L1", "writer": writer, "integration": integration, "heatmap":calendar, "page":pages["new"], "pages":pages,
              "session": str(session.root), "personal_data_used": False,
              "scope": "background storage and native input composition; no frontend focus or keyboard injection"}
    (session.root / "statistics-summary.json").write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    return result


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
