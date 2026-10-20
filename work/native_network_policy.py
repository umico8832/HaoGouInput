import hashlib
import json

import project


def definitions(host):
    policy = json.loads((project.ROOT / "native_network_guards.json").read_text())
    if policy["base_version"] != project.CONFIG["base_version"]:
        raise RuntimeError("Native network policy does not cover this engine version")
    return policy["hosts"][host]


def patches(binary, native, symbols, host):
    result = []
    for guard in definitions(host):
        address = symbols[guard["symbol"]]
        start = binary.virtual_address_to_offset(address)
        original = bytes(native[start:start + guard["size"]])
        if hashlib.sha256(original).hexdigest() != guard["sha256"]:
            raise RuntimeError("Native network guard function changed: " + guard["key"])
        offset = start + guard["site"]
        before, after = bytes.fromhex(guard["before"]), bytes.fromhex(guard["after"])
        if bytes(native[offset:offset + len(before)]) != before:
            raise RuntimeError("Native network guard instruction changed")
        if guard["kind"] == "branch":
            target = start + guard["failure_target"]
            prefix = bytes.fromhex(guard["failure_prefix"])
            if bytes(native[target:target + len(prefix)]) != prefix:
                raise RuntimeError("Native offline failure path changed")
        native[offset:offset + len(after)] = after
        result.append({"symbol": guard["symbol"], "address": hex(address + guard["site"]),
                       "offset": offset, "before": before.hex(), "after": after.hex(),
                       "native_policy": "offline_transports", "guard": guard["key"],
                       "purpose": "reject remote operation before transport or wait; retain native failure ABI"})
    return result


def verify(recorded, host):
    actual = {p["guard"]: p for p in recorded if p.get("native_policy") == "offline_transports"}
    expected = definitions(host)
    if set(actual) != {g["key"] for g in expected}:
        raise RuntimeError("Native network guard coverage is incomplete")
    for guard in expected:
        patch = actual[guard["key"]]
        if (patch.get("symbol", patch.get("method")) != guard["symbol"] or
                patch["before"] != guard["before"] or patch["after"] != guard["after"]):
            raise RuntimeError("Native network guard manifest changed")
    return {"guards": len(actual), "patched_bytes": sum(len(bytes.fromhex(p["after"])) for p in actual.values())}
