#!/usr/bin/env python3
"""Create a source-only HaoGouInput archive from an explicit allowlist."""

import argparse
import ast
import hashlib
import io
import json
import os
import re
import tarfile
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
FORMAT_VERSION = 1

ROOT_FILES = frozenset({
    ".githooks/commit-msg", ".gitignore", ".gitmessage.txt", "AGENTS.md",
    "Makefile", "README.md", "requirements.txt",
})

# Documents are taken by directory, so adding a release note does not change
# this verification tool.
DOC_SUFFIXES = frozenset({".md", ".html"})

# Every file below is source, a build/test dependency, or a reproducibility
# index. Local accessibility-permission helpers are deliberately absent.
WORK_FILES = frozenset({
    "work/first_install.py", "work/first_install_tool.swift", "work/test_first_install.py",
    "work/settings_ui_uninstall.swift", "work/uninstall_result.swift",
    "work/backup_storage.swift", "work/backup_application.swift", "work/backup_main.swift",
    "work/backup_platform.h", "work/backup_platform.m", "work/data_access_lock.h", "work/build_backup.py",
    "work/backup_tests.swift", "work/backup_ui_probe.mm", "work/backup_statistics_probe.mm", "work/run_backup_tests.py",
    "work/settings_ui_bridge.h", "work/settings_ui_bridge.mm", "work/settings_inventory_probe.mm",
    "work/run_settings_inventory.py", "work/settings_ui_spike.swift", "work/settings_ui_spike_probe.mm",
    "work/run_settings_ui_spike.py",
    "work/build_settings_ui.py", "work/settings_ui_main.swift", "work/settings_ui_model.swift", "work/settings_ui_views.swift",
    "work/settings_ui_statistics.swift", "work/settings_ui_tables.swift", "work/settings_ui_guard_client.swift",
    "work/run_settings_ui_bridge_tests.py", "work/settings_ui_bridge_probe.mm",
    "work/run_settings_tables_tests.py", "work/settings_tables_probe.mm",
    "work/run_settings_ui_write_tests.py", "work/settings_ui_write_probe.mm",
    "work/settings_ui_write_receiver.mm",
    "work/accept_keyboard.py", "work/app_update.py", "work/audit_binary.py",
    "work/base_program.json", "work/build_assets.swift",
    "work/build_input_source_guard.py", "work/build_offline.py",
    "work/build_preferences.py", "work/check_commit_message.py", "work/check_docs.py",
    "work/candidate_skin.py",
    "work/compare_input.py", "work/component_policy.py",
    "work/contacts_probe.mm", "work/core_adapter_host_probe.m",
    "work/core_adapter_probe.mm", "work/core_capsule.py",
    "work/core_capsule_regressions.py", "work/core_integrity.py",
    "work/custom_phrases_probe.mm", "work/deploy.py",
    "work/developer_window.h", "work/developer_window_probe.m",
    "work/development_hygiene.py", "work/development_retention.py", "work/test_development_hygiene.py", "work/test_single_installation.py",
    "work/delivery_regressions.py", "work/device_grade_policy.py",
    "work/device_grade_probe.mm", "work/dictionary_save_guard.h",
    "work/dictionary_save_guard.mm", "work/dictionary_save_guard_probe.mm",
    "work/dictionary_import.h", "work/dictionary_import.mm", "work/dictionary_import_probe.mm",
    "work/dictionary_import_client_probe.mm", "work/run_dictionary_import_tests.py",
    "work/engine_host_probe.mm", "work/engine_input_contract_probe.h",
    "work/engine_input_contract_probe.mm", "work/engine_learning_probe.h",
    "work/engine_learning_probe.mm", "work/engine_probe.mm",
    "work/engine_research_probe.mm", "work/frontend_trace.mm",
    "work/ime_frontend_probe.m", "work/import_base_program.py",
    "work/input_comparison_probe.mm", "work/input_core_adapter.h",
    "work/input_core_adapter.mm", "work/input_source_guard_client.h",
    "work/input_source_guard_client.mm",
    "work/input_source_guard_app_requests.swift", "work/input_source_guard_frontend_resources.h",
    "work/input_source_guard_input.h", "work/input_source_guard_input.mm",
    "work/input_source_guard_client_tests.mm",
    "work/input_source_guard_coordinator.swift",
    "work/input_source_guard_coordinator_tests.swift",
    "work/input_source_guard_control_probe.mm", "work/input_source_guard_control_tests.swift",
    "work/input_source_guard_launch.swift",
    "work/input_source_guard_launch_probe.mm",
    "work/input_source_guard_launch_tests.swift",
    "work/input_source_guard_lifecycle_tests.py",
    "work/input_source_guard_mac.swift", "work/input_source_guard_main.swift",
    "work/input_source_guard_platform.h", "work/input_source_guard_platform.m",
    "work/input_source_guard_policy.swift",
    "work/input_source_guard_production_context.swift",
    "work/input_source_guard_production_main.swift",
    "work/input_source_guard_request_tests.mm",
    "work/input_source_guard_sandbox_tests.swift",
    "work/input_source_guard_service.swift",
    "work/input_source_guard_settings.swift",
    "work/input_source_guard_settings_tests.swift",
    "work/input_source_guard_storage.swift",
    "work/input_source_guard_test_context.swift",
    "work/input_source_guard_tests.swift", "work/input_source_guard_ui_probe.mm",
    "work/install_test_copy.py", "work/installation_control.swift", "work/legacy_update.py",
    "work/local_regressions.mm", "work/local_settings.h",
    "work/local_settings.mm", "work/local_settings_probe.mm",
    "work/menu_focus_client.swift", "work/menu_launch_smoke.swift",
    "work/native_network_guards.json",
    "work/native_network_policy.py", "work/native_network_probe.mm",
    "work/network_audit.py", "work/network_observation.py",
    "work/network_policy.py", "work/network_probe.mm",
    "work/network_review.json", "work/objc_original.txt",
    "work/observe_input_resources.py", "work/offline_compatibility.mm",
    "work/offline_network.h", "work/offline_network.mm",
    "work/phrase_status_probe.mm", "work/phrase_startup_probe.mm", "work/preferences-objc.txt",
    "work/preferences-symbols.txt", "work/preferences_customization.mm", "work/preferences_runtime.h",
    "work/preferences_ui_probe.mm", "work/project.json", "work/project.py",
    "work/read_phrase_status.swift", "work/register_input.swift", "work/release.py", "work/resource_monitor.py",
    "work/run_contacts_tests.py", "work/run_core_adapter_tests.py",
    "work/run_custom_phrases_tests.py", "work/run_device_grade_tests.py",
    "work/run_dictionary_save_guard_tests.py",
    "work/run_engine_host_tests.py", "work/run_engine_research.py",
    "work/run_frontend_trace.py", "work/run_input_source_guard_launch_tests.py",
    "work/run_input_source_guard_tests.py", "work/run_input_source_guard_ui.py",
    "work/input_source_guard_picker_accessibility.swift",
    "work/input_source_guard_frontend_main.swift", "work/input_source_guard_frontend_probe.m",
    "work/run_input_source_guard_frontend.py", "work/test_input_source_guard_frontend.py",
    "work/input_source_audit.swift", "work/keyboard_settings_controls.swift",
    "work/run_layout_tests.py", "work/run_menu_launch_tests.py",
    "work/run_native_network_tests.py", "work/run_network_tests.py",
    "work/run_performance_preflight.py", "work/run_probe.py",
    "work/run_settings_tests.py", "work/run_settings_window_tests.py",
    "work/run_settings_navigation_tests.py", "work/settings_navigation_probe.mm",
    "work/settings_semantic_probe.h", "work/settings_semantic_probe.swift",
    "work/settings_statistics_request_probe.mm",
    "work/run_statistics_popover_tests.py", "work/run_statistics_tests.py",
    "work/settings_ui_inspect.swift", "work/settings_window_probe.mm",
    "work/source_bundle.py",
    "work/stage_core_data.py", "work/statistics_heatmap.h",
    "work/statistics_heatmap.mm", "work/statistics_heatmap_probe.mm",
    "work/statistics_page_probe.mm", "work/statistics_persistence_probe.mm",
    "work/statistics_popover_probe.mm", "work/statistics_storage.h",
    "work/statistics_storage.mm", "work/statistics_writer_probe.mm",
    "work/status.py", "work/test_guard_probe.mm", "work/test_input_source.py",
    "work/test_input_source_guard_validation.py", "work/test_input_source_helpers.py",
    "work/test_input_source_preferences.swift", "work/test_input_source_registration.swift",
    "work/test_isolation.h", "work/test_isolation.mm",
    "work/test_process_lifecycle.py", "work/test_session.py", "work/test_dictionary_guard_harness.py",
    "work/test_sources.swift", "work/tooling_regressions.py",
    "work/ui_helpers.h", "work/ui_helpers.mm", "work/verify_contacts_build.py",
})

ASSET_FILES = frozenset({
    "work/assets/haogou-color-h.png", "work/assets/haogou-flat-h.png",
    "work/assets/haogou-letter-h.svg", "work/assets/haogou-mono-h.png",
    "work/assets/icon-edit-prompts.json",
    "work/assets/candidate-skin/make_h.py",
    "work/assets/candidate-skin/out/Skin_chars_0.png", "work/assets/candidate-skin/out/Skin_chars_0@2x.png",
    "work/assets/candidate-skin/out/Skin_chars_0_10.png", "work/assets/candidate-skin/out/Skin_chars_0_10@2x.png",
    "work/assets/candidate-skin/out/SkinDark_chars_0.png", "work/assets/candidate-skin/out/SkinDark_chars_0@2x.png",
    "work/assets/candidate-skin/out/SkinDark_chars_0_10.png", "work/assets/candidate-skin/out/SkinDark_chars_0_10@2x.png",
})

ANALYSIS_FILES = frozenset({
    "analysis/engine-0.5.17/REPORT.md", "analysis/engine-0.5.17/addr2func.py",
    "analysis/engine-0.5.17/bl_index.tsv", "analysis/engine-0.5.17/index_calls.py",
    "analysis/engine-0.5.17/input-contract.md",
    "analysis/engine-0.5.17/learning-persistence.md",
    "analysis/engine-0.5.17/model-dependencies.md",
    "analysis/engine-0.5.17/re_tool.py", "analysis/engine-0.5.17/vaddr.py",
})

ALLOWLIST = ROOT_FILES | WORK_FILES | ASSET_FILES | ANALYSIS_FILES
FORBIDDEN_PARTS = frozenset({".git", "build", "outputs", "private", "__pycache__"})
LOCAL_FILE_REFERENCE = re.compile(r"(?<![A-Za-z0-9_.-])([A-Za-z0-9_./-]+\.(?:py|m|mm|h|swift|json|txt))(?![A-Za-z0-9_.-])")


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


def digest_stream(stream):
    value = hashlib.sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        value.update(block)
    return value.hexdigest()


def doc_files():
    docs = ROOT / "docs"
    if not docs.is_dir():
        return frozenset()
    return frozenset(path.relative_to(ROOT).as_posix() for path in docs.rglob("*")
                     if path.suffix in DOC_SUFFIXES and path.is_file())


def active_allowlist():
    return ALLOWLIST | doc_files()


def check_parents(relative):
    current = ROOT
    for part in Path(relative).parts[:-1]:
        current /= part
        if current.is_symlink():
            raise RuntimeError("Allowlisted source parent is a symlink: " + str(current))


def local_work_path(name):
    for candidate in (ROOT / "work" / name, ROOT / name):
        if candidate.is_file() and not FORBIDDEN_PARTS.intersection(candidate.relative_to(ROOT).parts):
            return candidate.relative_to(ROOT).as_posix()
    return None


def dependency_gaps(allowlist):
    gaps = set()
    modules = {Path(relative).stem: relative for relative in allowlist
               if relative.startswith("work/") and relative.endswith(".py")}
    for relative in sorted(allowlist):
        path = ROOT / relative
        if path.suffix not in {".py", ".m", ".mm", ".h", ".swift", ".json", ".txt"}:
            continue
        text = path.read_text(encoding="utf-8", errors="strict")
        if path.suffix == ".py":
            try:
                tree = ast.parse(text, filename=relative)
            except SyntaxError as error:
                raise RuntimeError("Cannot inspect Python dependency: " + relative) from error
            for node in ast.walk(tree):
                if isinstance(node, ast.Import):
                    names = [alias.name.split(".")[0] for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    names = [node.module.split(".")[0]]
                else:
                    names = []
                for name in names:
                    target = ROOT / "work" / (name + ".py")
                    if target.is_file() and modules.get(name) not in allowlist:
                        gaps.add(target.relative_to(ROOT).as_posix())
        if path.suffix in {".m", ".mm", ".h"}:
            for include in re.findall(r'^\s*#(?:include|import)\s+"([^"]+)"', text, re.MULTILINE):
                target = (path.parent / include).resolve()
                if target.is_file() and ROOT in target.parents:
                    target_relative = target.relative_to(ROOT).as_posix()
                    if target_relative not in allowlist:
                        gaps.add(target_relative)
        for name in LOCAL_FILE_REFERENCE.findall(text):
            target_relative = local_work_path(name)
            if target_relative and target_relative not in allowlist:
                gaps.add(target_relative)
    return sorted(gaps)


def checked_files():
    allowlist = active_allowlist()
    rows = []
    for relative in sorted(allowlist):
        path = ROOT / relative
        parts = Path(relative).parts
        if Path(relative).is_absolute() or ".." in parts:
            raise RuntimeError("Invalid allowlisted source path: " + relative)
        check_parents(relative)
        if FORBIDDEN_PARTS & set(parts) or not path.is_file() or path.is_symlink():
            raise RuntimeError("Invalid allowlisted source path: " + relative)
        rows.append({"path": relative, "bytes": path.stat().st_size, "sha256": digest(path)})
    gaps = dependency_gaps(allowlist)
    if gaps:
        raise RuntimeError("Allowlist omits local source dependencies: " + ", ".join(gaps))
    return rows


def manifest(rows):
    return {
        "format": FORMAT_VERSION,
        "scope": "source-only; original program and all private or generated data are excluded",
        "exclusions": ["work/private", "work/build", "outputs", ".git", "original binaries",
                       "personal data", "credentials", "permission helper sources"],
        "files": rows,
    }


def create(output):
    output = Path(output).expanduser().absolute()
    if output.exists() or output.is_symlink():
        raise RuntimeError("Refusing to overwrite archive: " + str(output))
    output.parent.mkdir(parents=True, exist_ok=True)
    rows = checked_files()
    payload = (json.dumps(manifest(rows), ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    with tempfile.TemporaryDirectory(prefix=".haogou-source-", dir=output.parent) as temporary:
        staged = Path(temporary) / "source.tar.gz"
        with tarfile.open(staged, "x:gz") as archive:
            for row in rows:
                archive.add(ROOT / row["path"], arcname=row["path"], recursive=False)
            info = tarfile.TarInfo("SOURCE-MANIFEST.json")
            info.size = len(payload)
            info.mode = 0o644
            archive.addfile(info, io.BytesIO(payload))
        if checked_files() != rows:
            raise RuntimeError("Source changed while the archive was being created")
        expected = {row["path"]: row for row in rows}
        with tarfile.open(staged, "r:gz") as archive:
            entries = archive.getmembers()
            members = {member.name: member for member in entries if member.isfile()}
            if len(entries) != len(members) or set(members) != set(expected) | {"SOURCE-MANIFEST.json"}:
                raise RuntimeError("Archive member list differs from the allowlist")
            for name, row in expected.items():
                stream = archive.extractfile(members[name])
                if stream is None or members[name].size != row["bytes"] or digest_stream(stream) != row["sha256"]:
                    raise RuntimeError("Archive content differs from the source manifest: " + name)
        os.link(staged, output)
    return {"archive": str(output), "files": len(rows), "source_bytes": sum(row["bytes"] for row in rows)}


def main():
    parser = argparse.ArgumentParser(description="Create an allowlisted HaoGouInput source archive.")
    parser.add_argument("command", choices=("check", "create"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.command == "check":
        print(json.dumps(manifest(checked_files()), ensure_ascii=False, indent=2))
        return
    if args.output is None:
        parser.error("create requires --output")
    print(json.dumps(create(args.output), ensure_ascii=False))


if __name__ == "__main__":
    main()
