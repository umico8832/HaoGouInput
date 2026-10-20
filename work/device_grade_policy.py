import struct

GRADE_REFRESH = "__ZN19_sgime_core_pinyin_13n_deviceModel20device_model_manager16CheckDeviceGradeEv"
GRADE_RUN = "__ZN19_sgime_core_pinyin_13n_deviceModel18DeviceGradeManager14RunDeviceGradeERNS0_18DeviceGradeContextEb"
GRADE_REQUEST = "__ZN19_sgime_core_pinyin_13n_deviceModel18DeviceGradeManager14ExecuteRequestEiRKNS0_18DeviceGradeContextERi"
CALL_OFFSET = 0x94
CALL_BEFORE = bytes.fromhex("35e7ff97")
REQUEST_BEFORE = bytes.fromhex("ff4304d1fc6f0da9")
NOP = bytes.fromhex("1f2003d5")
FALSE = bytes.fromhex("000080d2c0035fd6")


def patches(binary, native, symbols):
    if any(name not in symbols for name in (GRADE_REFRESH, GRADE_RUN, GRADE_REQUEST)):
        raise RuntimeError("Required device-grade native symbols are missing")
    address = symbols[GRADE_REFRESH] + CALL_OFFSET
    offset = binary.virtual_address_to_offset(address)
    before = bytes(native[offset:offset + 4])
    instruction = struct.unpack("<I", before)[0]
    immediate = instruction & 0x03ffffff
    if immediate & 0x02000000:
        immediate -= 0x04000000
    if before != CALL_BEFORE or instruction >> 26 != 0x25 or address + immediate * 4 != symbols[GRADE_RUN]:
        raise RuntimeError("Device-grade callsite differs from the inspected baseline")
    targets = [
        (GRADE_REFRESH, address, CALL_BEFORE, NOP, "C++ void(this); native initialized context remains unchanged",
         "skip online device assessment while preserving cached model selection and local loading"),
        (GRADE_REQUEST, symbols[GRADE_REQUEST], REQUEST_BEFORE, FALSE,
         "C++ bool(this, int, const DeviceGradeContext&, int&); output unchanged on failure",
         "reject offline device-grade requests before either synchronous transport can wait"),
    ]
    result = []
    for name, address, expected, payload, abi, purpose in targets:
        offset = binary.virtual_address_to_offset(address)
        before = bytes(native[offset:offset + len(expected)])
        if before != expected:
            raise RuntimeError("Device-grade patch preimage differs: " + name)
        native[offset:offset + len(payload)] = payload
        result.append({"symbol": name, "type": abi, "address": hex(address), "offset": offset,
                       "before": before.hex(), "after": payload.hex(), "purpose": purpose,
                       "native_policy": "offline_device_grade"})
    return result


def verify(recorded):
    found = [p for p in recorded if p.get("native_policy") == "offline_device_grade"]
    expected = {GRADE_REFRESH: (CALL_BEFORE.hex(), NOP.hex()),
                GRADE_REQUEST: (REQUEST_BEFORE.hex(), FALSE.hex())}
    if len(found) != len(expected):
        raise RuntimeError("Offline device-grade protections are incomplete")
    actual = {p.get("symbol", p.get("method")): (p["before"], p["after"]) for p in found}
    if actual != expected:
        raise RuntimeError("Offline device-grade protections differ from policy")
    return {"guards": len(found), "patched_instruction_bytes": sum(len(bytes.fromhex(p["after"])) for p in found)}
