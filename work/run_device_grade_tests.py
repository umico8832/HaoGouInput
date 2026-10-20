import argparse
import json
from pathlib import Path
import struct

import core_integrity
import device_grade_policy as policy
import project
from test_session import TestSession, sign


NATIVE_SYMBOLS = {
    "parameters": "__ZN19_sgime_core_pinyin_12t_parameters11GetInstanceEv",
    "manager": "__ZN19_sgime_core_pinyin_9n_newDict13t_dictManager11GetInstanceEv",
    "enable_grade": "__ZN19_sgime_core_pinyin_12t_parameters20SetDeviceModelEnableENS_16ModelEnableStateE",
    "async_load": "__ZN19_sgime_core_pinyin_12t_parameters25SetGenerateModelAsyncLoadEb",
    "get_callback": "__ZN19_sgime_core_pinyin_12t_parameters26GetGenModelProcessCallBackEv",
    "check": "__ZN19_sgime_core_pinyin_9n_newDict13t_dictManager31CheckDeviceGradeAndLoadGenModelEv",
    "show": "__Z21core_on_keyboard_showv",
    "hide": "__Z21core_on_keyboard_hidev",
    "grader": "__ZN19_sgime_core_pinyin_13n_deviceModel18DeviceGradeManager11GetInstanceEv",
    "request": policy.GRADE_REQUEST,
    "logic": "__Z17gateway_get_logicv",
}


def inject_device_wait(session):
    path = session.app / "Contents/MacOS/HaoGouInput"
    session.validate()
    owner, native = core_integrity.native(path)
    symbols = {s.name: s.value for s in native.symbols}
    address = symbols[policy.GRADE_RUN]
    slots = [b.address for b in native.bindings if b.has_symbol and b.symbol.name == "_usleep"]
    if len(slots) != 1:
        raise RuntimeError("Isolated native sleep import is unavailable")
    slot = slots[0]
    pages = ((slot & ~0xfff) - ((address + 16) & ~0xfff)) // 4096
    if not -(1 << 20) <= pages < (1 << 20) or slot % 8:
        raise RuntimeError("Fault injection target is out of range")
    pages &= (1 << 21) - 1
    tag = 123457
    instructions = [0xa9bf7bfd, 0x910003fd, 0x52800000 | ((tag & 0xffff) << 5),
                    0x72a00000 | ((tag >> 16) << 5),
                    0x90000010 | ((pages & 3) << 29) | ((pages >> 2) << 5),
                    0xf9400210 | (((slot & 0xfff) // 8) << 10),
                    0xd63f0200, 0xa8c17bfd, 0xd65f03c0]
    data = bytearray(path.read_bytes())
    if data[:4] != bytes.fromhex("cffaedfe"):
        raise RuntimeError("Fault injection requires the isolated ARM64 slice")
    offset = native.virtual_address_to_offset(address)
    data[offset:offset + len(instructions) * 4] = struct.pack("<" + "I" * len(instructions), *instructions)
    path.write_bytes(data)
    sign(path)
    sign(session.app)
    symbol_file = session.root / "device-native-symbols.json"
    symbol_file.write_text(json.dumps(NATIVE_SYMBOLS, indent=2) + "\n")
    return symbol_file


def run(source=None, baseline=False):
    session = TestSession().prepare(source=source)
    session.check_isolation()
    symbols = inject_device_wait(session)
    probe = session.compile_probe("device-grade-probe.dylib", ["device_grade_probe.mm"],
                                  libraries=[session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"])
    path = session.root / "device-grade.json"
    environment = {"HAOGOU_DEVICE_SYMBOLS": str(symbols), "HAOGOU_DEVICE_REPORT": str(path)}
    if baseline:
        environment["HAOGOU_DEVICE_BASELINE"] = "1"
    result = session.launch([path], probe=probe, environment=environment)[0]
    if not result.get("passed"):
        raise RuntimeError("Device-grade regression failed; inspect synthetic report at " + str(path))
    return {"passed": True, "session": str(session.root), "result": result,
            "scope": "isolated native model callbacks and core keyboard-show/hide smoke checks; system client switching pending; no real HTTP request"}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline", type=Path)
    args = parser.parse_args()
    print(json.dumps(run(args.baseline, bool(args.baseline)), ensure_ascii=False, indent=2))
