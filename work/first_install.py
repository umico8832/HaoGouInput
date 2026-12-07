#!/usr/bin/env python3
import argparse
import base64
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

import app_update
import project
import release

RECEIPT_ID = "dev.sgoff.pkg.first-install"
INSTALL_RELATIVE = project.INSTALL.relative_to("/")
# 安装器的欢迎页和结束页。安装器用系统外观渲染 HTML，颜色随深浅色自适应。
PAGE_STYLE = """<!doctype html><meta charset="utf-8"><meta name="color-scheme" content="light dark">
<style>
body{font:13px -apple-system,"PingFang SC",sans-serif;line-height:1.6;margin:0 4px}
h1{font-size:15px;font-weight:600;margin:0 0 10px}
h2{font-size:13px;font-weight:600;margin:16px 0 4px}
ol,ul{padding-left:20px;margin:4px 0}
li{margin:2px 0}
p{margin:6px 0}
.note{color:#808080}
</style>
"""

WELCOME = PAGE_STYLE + """<h1>好狗输入法 {version}</h1>
<p>基于搜狗输入法 Mac 版精简的离线拼音输入法。不联网，词库、学习记录和输入统计只保存在这台 Mac 上。</p>
<h2>安装前</h2>
<ul>
<li>需要 Apple Silicon Mac，macOS {minimum} 或更新版本。</li>
<li>安装包只用于首次安装，发现已经装了好狗时会停止。要重装，请先在好狗设置的“数据”页卸载。旧版设置没有卸载入口时，可使用“卸载好狗输入法.command”。个人数据默认保留。</li>
<li>安装时按系统要求输入管理员密码。</li>
</ul>
"""

CONCLUSION = PAGE_STYLE + """<h1>还差一步：把好狗添加到输入法</h1>
<ol>
<li>打开“系统设置 → 键盘”，在“文字输入”一栏点“编辑…”。</li>
<li>点左下角“+”，在左侧选“简体中文”，找到“好狗输入法”，点“添加”。</li>
<li>从菜单栏的输入法菜单切到好狗输入法，打几个字试试。</li>
</ol>
<p class="note">列表里找不到好狗时，先退出并重新打开系统设置；仍然没有就注销后重新登录。系统询问是否允许第三方输入法时，确认名称是好狗输入法后允许。</p>
<h2>之后</h2>
<ul>
<li>设置：切到好狗后，点菜单栏的输入法菜单，选“设置…”。</li>
<li>卸载：打开好狗设置的“数据”页，点“卸载…”，按系统提示授权。个人数据默认保留，勾选同时删除个人数据后会移入废纸篓。</li>
</ul>
"""


def run(*arguments):
    subprocess.run([str(value) for value in arguments], check=True)


def trash(path):
    run("/usr/bin/trash", "-s", path)


def compile_tool(destination, *, standalone=True):
    run("xcrun", "swiftc", "-parse-as-library", "-target", "arm64-apple-macos" + project.CONFIG["minimum_macos"],
        project.ROOT / "first_install_tool.swift", project.ROOT / "uninstall_result.swift", "-o", destination)
    if standalone:
        run("/usr/bin/codesign", "--verify", "--strict", destination)


def write_uninstaller(tool, destination):
    encoded = base64.b64encode(tool.read_bytes()).decode("ascii")
    lines = "\n".join(encoded[index:index + 76] for index in range(0, len(encoded), 76))
    checksum = release.digest(tool)
    destination.write_text("""#!/bin/sh
set -eu
umask 077
for argument in "$@"; do
    if [ "$argument" = "--help" ]; then
        printf '%s\\n' '用法 ./卸载好狗输入法.command [--trash-data]' '默认保留个人数据。--trash-data 将当前账户的好狗数据移入废纸篓。' '请以当前登录用户运行，程序移除时会请求管理员授权。'
        exit 0
    fi
done
temporary=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/haogou-uninstall.XXXXXXXX")
temporary=$(CDPATH= cd -- "$temporary" && pwd -P)
tool="$temporary/tool"
cleanup() {
    if [ -x "$tool" ]; then "$tool" trash-temporary "$temporary" || printf '%s\\n' "临时工具保留于 $temporary" >&2; fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
/usr/bin/base64 -D > "$tool" <<'HAOGOU_TOOL'
""" + lines + "\nHAOGOU_TOOL\n" +
        'actual=$(/usr/bin/shasum -a 256 "$tool")\n' +
        'if [ "${actual%% *}" != "' + checksum + '" ]; then\n' +
        '    printf \'%s\\n\' "卸载工具校验失败，临时目录保留于 $temporary" >&2\n    exit 1\nfi\n' +
        '/bin/chmod 700 "$tool"\n"$tool" uninstall "$@"\n', encoding="utf-8")
    destination.chmod(0o755)


def normalize_payload(root):
    for path in [root, *root.rglob("*")]:
        if path.is_symlink():
            continue
        mode = path.stat().st_mode
        path.chmod(0o755 if path.is_dir() or mode & 0o111 else 0o644)


def disable_relocation(components):
    for component in components:
        component["BundleIsRelocatable"] = False
        component["BundleIsVersionChecked"] = False
        component["BundleHasStrictIdentifier"] = True
        component["BundleOverwriteAction"] = "upgrade"
        disable_relocation(component.get("ChildBundles", []))


def distribution(component, resources, destination):
    root = ET.Element("installer-gui-script", {"minSpecVersion": "2"})
    ET.SubElement(root, "title").text = project.CONFIG["display_name"]
    ET.SubElement(root, "options", {"customize": "never", "require-scripts": "true", "hostArchitectures": "arm64"})
    ET.SubElement(root, "domains", {"enable_anywhere": "false", "enable_currentUserHome": "false", "enable_localSystem": "true"})
    volume = ET.SubElement(root, "volume-check")
    allowed = ET.SubElement(volume, "allowed-os-versions")
    ET.SubElement(allowed, "os-version", {"min": project.CONFIG["minimum_macos"]})
    ET.SubElement(root, "welcome", {"file": "欢迎.html", "mime-type": "text/html"})
    ET.SubElement(root, "conclusion", {"file": "首次启用.html", "mime-type": "text/html"})
    choices = ET.SubElement(root, "choices-outline")
    ET.SubElement(choices, "line", {"choice": "install"})
    choice = ET.SubElement(root, "choice", {"id": "install", "visible": "false"})
    ET.SubElement(choice, "pkg-ref", {"id": RECEIPT_ID})
    ref = ET.SubElement(root, "pkg-ref", {"id": RECEIPT_ID, "version": project.CONFIG["version"], "onConclusion": "none"})
    ref.text = component.name
    ET.ElementTree(root).write(destination, encoding="utf-8", xml_declaration=True)
    # 样式表里有花括号，不能用 format。
    welcome = WELCOME.replace("{version}", project.CONFIG["version"]).replace(
        "{minimum}", project.CONFIG["minimum_macos"].removesuffix(".0"))
    (resources / "欢迎.html").write_text(welcome, encoding="utf-8")
    (resources / "首次启用.html").write_text(CONCLUSION, encoding="utf-8")


def installer_script(action):
    minimum = project.CONFIG["minimum_macos"]
    version_check = r"""version=$(/usr/libexec/PlistBuddy -c 'Print :ProductVersion' "${{target%/}}/System/Library/CoreServices/SystemVersion.plist")
if ! /usr/bin/awk -v version="$version" -v minimum="{minimum}" '
    BEGIN {{
        if (version !~ /^[0-9]+([.][0-9]+)?([.][0-9]+)?$/) exit 1
        split(version, actual, ".")
        split(minimum, required, ".")
        for (i = 1; i <= 3; i++) {{
            if (actual[i] + 0 < required[i] + 0) exit 1
            if (actual[i] + 0 > required[i] + 0) exit 0
        }}
    }}' </dev/null; then
    printf '%s\n' '好狗输入法需要 macOS {minimum} 或更新版本。' >&2
    exit 1
fi
""".format(minimum=minimum) if action == "preflight" else ""
    return ('#!/bin/sh\nset -eu\ntarget=${3:?Installer target root required}\n' + version_check +
            'script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)\n'
            'exec "$script_dir/installer-tool" ' + action + ' "$target"\n')


def inspect_package(package, stage, expected, tool):
    expanded = stage / "expanded"
    run("/usr/sbin/pkgutil", "--expand-full", package, expanded)
    packages = list(expanded.rglob("PackageInfo"))
    if len(packages) != 1:
        raise RuntimeError("Expected exactly one component package")
    info = ET.parse(packages[0]).getroot()
    if info.get("identifier") != RECEIPT_ID or info.get("install-location") != "/":
        raise RuntimeError("Package identity or install location differs")
    component = packages[0].parent
    payload = component / "Payload"
    extracted = payload / INSTALL_RELATIVE
    if release.build_inventory(extracted) != expected:
        raise RuntimeError("Expanded payload differs from staged application")
    allowed = {"Library", "Library/Input Methods", INSTALL_RELATIVE.as_posix()}
    for path in payload.rglob("*"):
        relative = path.relative_to(payload).as_posix()
        if relative not in allowed and not relative.startswith(INSTALL_RELATIVE.as_posix() + "/"):
            raise RuntimeError("Unexpected package payload path")
    scripts = component / "Scripts"
    if {path.name for path in scripts.iterdir()} != {"preinstall", "postinstall", "installer-tool"}:
        raise RuntimeError("Unexpected package scripts")
    for name in ("preinstall", "postinstall", "installer-tool"):
        if name != "installer-tool":
            run("/bin/sh", "-n", scripts / name)
        if (scripts / name).stat().st_mode & 0o777 != 0o755:
            raise RuntimeError("Installer script is not mode 0755")
    if release.digest(scripts / "installer-tool") != release.digest(tool):
        raise RuntimeError("Packaged installer helper differs")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", extracted)
    bom = subprocess.check_output(["/usr/bin/lsbom", "-p", "mug", str(component / "Bom")], text=True)
    for line in bom.splitlines():
        mode, uid, gid = line.split()
        permissions = int(mode, 8)
        if (uid, gid) != ("0", "0") or (permissions & 0o170000 != 0o120000 and permissions & 0o022):
            raise RuntimeError("Payload has unexpected ownership or writable permissions")
    return {"level": "L1", "payload_matches_staging": True, "root_wheel_ownership": True,
            "group_other_writable": False, "scripts_syntax_and_modes_checked": True,
            "application_signature_verified": True, "bom_entries": len(bom.splitlines())}


def build():
    outputs = project.ROOT.parent / "outputs"
    outputs.mkdir(exist_ok=True)
    stem = "HaoGouInput-" + project.CONFIG["version"] + "-arm64"
    destinations = [outputs / (stem + ".pkg"), outputs / "卸载好狗输入法.command",
                    outputs / (stem + "-首次安装检查.json")]
    if any(path.is_symlink() or (path.exists() and not path.is_file()) for path in destinations):
        raise RuntimeError("Output paths must be ordinary files")
    app_update.verify_app(project.APP)
    metadata = plistlib.loads((project.APP / "Contents/Info.plist").read_bytes())
    if metadata.get("HaoGouProjectVersion") != project.CONFIG["version"]:
        raise RuntimeError("Build product version differs from project.json. Run make build first.")
    settings = project.settings_bundle(project.APP)
    uninstaller = settings / "Contents/Helpers/HaoGouUninstall.app"
    for bundle in (project.APP, settings, uninstaller):
        info = bundle / "Contents/Info.plist"
        if not info.is_file() or plistlib.loads(info.read_bytes()).get("LSMinimumSystemVersion") != project.CONFIG["minimum_macos"]:
            raise RuntimeError("Build product requirements or uninstaller differ from project.json. Run make build first.")
    original = release.build_inventory(project.APP)
    tool_sources = {name: release.digest(project.ROOT / name)
                    for name in ("first_install.py", "first_install_tool.swift", "uninstall_result.swift")}
    stage = Path(tempfile.mkdtemp(prefix="haogou-first-install-"))
    published = []
    try:
        payload = stage / "root"
        app = payload / INSTALL_RELATIVE
        app.parent.mkdir(parents=True)
        run("/usr/bin/ditto", "--norsrc", "--noextattr", project.APP, app)
        normalize_payload(payload)
        staged_inventory = release.build_inventory(app)
        if staged_inventory[0] != original[0]:
            raise RuntimeError("Staging changed application files")
        scripts = stage / "scripts"
        scripts.mkdir()
        tool = scripts / "installer-tool"
        compile_tool(tool)
        for name, action in (("preinstall", "preflight"), ("postinstall", "postinstall")):
            script = scripts / name
            script.write_text(installer_script(action), encoding="utf-8")
            script.chmod(0o755)
        components = stage / "components.plist"
        run("/usr/bin/pkgbuild", "--analyze", "--root", payload, components)
        component_data = plistlib.loads(components.read_bytes())
        disable_relocation(component_data)
        components.write_bytes(plistlib.dumps(component_data))
        component = stage / "HaoGouInput-component.pkg"
        package_result = subprocess.run(
            ["/usr/bin/pkgbuild", "--root", str(payload), "--install-location", "/", "--identifier", RECEIPT_ID,
             "--version", project.CONFIG["version"], "--ownership", "recommended",
             "--component-plist", str(components), "--scripts", str(scripts), str(component)],
            check=True, text=True, stderr=subprocess.PIPE)
        if package_result.stderr:
            print(package_result.stderr, end="", file=sys.stderr)
        resources = stage / "resources"
        resources.mkdir()
        dist = stage / "Distribution"
        distribution(component, resources, dist)
        package = stage / destinations[0].name
        run("/usr/bin/productbuild", "--distribution", dist, "--resources", resources,
            "--package-path", stage, package)
        report = inspect_package(package, stage, staged_inventory, tool)
        uninstaller = stage / destinations[1].name
        write_uninstaller(tool, uninstaller)
        run("/bin/sh", "-n", uninstaller)
        if tool_sources != {name: release.digest(project.ROOT / name) for name in tool_sources}:
            raise RuntimeError("Installer sources changed during packaging")
        if release.build_inventory(project.APP) != original:
            raise RuntimeError("Build changed during packaging, retry after the other build completes")
        report.update({"version": project.CONFIG["version"], "package": package.name,
                       "package_sha256": release.digest(package), "uninstaller_sha256": release.digest(uninstaller),
                       "developer_signed": False, "notarized": False, "installer_sources": tool_sources,
                       "acceptance": "pending_user_L3_clean_account_install_enable_type_uninstall",
                       "application_backend_regression": "not_run_by_this_target",
                       "pkgbuild_diagnostics": package_result.stderr.splitlines()})
        (stage / destinations[2].name).write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
        for destination in destinations:
            if destination.exists():
                trash(destination)
            os.link(stage / destination.name, destination)
            published.append(destination)
        print(json.dumps({"outputs": [str(path) for path in destinations], "level": "L1"}, ensure_ascii=False))
    except BaseException:
        for path in published:
            trash(path)
        raise
    finally:
        trash(stage)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["build"])
    parser.parse_args()
    with release.release_lock():
        build()
