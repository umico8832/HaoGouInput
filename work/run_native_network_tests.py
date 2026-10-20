import json

import native_network_policy
import core_integrity
from test_session import TestSession


def run(session=None):
    session = session or TestSession().prepare()
    session.check_isolation()
    fixture = session.root / "native-network-local.bin"
    fixture.write_bytes(b"synthetic local resource\n")
    results = {}
    for host, preferences in [("main", False), ("settings", True)]:
        symbols = {g["key"]: g["symbol"] for g in native_network_policy.definitions(host)}
        symbols.update(http_ctor="__ZN16SGHttpClientImplC1Ev", http_dtor="__ZN16SGHttpClientImplD1Ev",
                       ws_ctor="__ZN21SGWebSocketClientImplC1Ev", ws_dtor="__ZN21SGWebSocketClientImplD1Ev")
        binary = (session.settings if preferences else session.app) / "Contents/MacOS" / ("HaoGouSettings" if preferences else "HaoGouInput")
        owner, native = core_integrity.native(binary)
        addresses = {s.name: s.value for s in native.symbols}
        anchor = addresses[symbols["http_ctor"]]
        symbols = {key: {"name": name, "relative": addresses[name] - anchor,
                         "instruction": int.from_bytes(bytes(native.get_content_from_virtual_address(addresses[name], 4)), "little")}
                   for key, name in symbols.items()}
        definitions = session.root / ("native-network-symbols-" + host + ".json")
        definitions.write_text(json.dumps(symbols, indent=2) + "\n")
        probe = session.compile_probe("native-network-" + host + ".dylib", ["native_network_probe.mm"], preferences=preferences)
        report = session.root / ("native-network-" + host + ".json")
        report.unlink(missing_ok=True)
        result = session.launch([report], probe=probe, preferences=preferences,
                                environment={"HAOGOU_NATIVE_NETWORK_SYMBOLS": str(definitions),
                                             "HAOGOU_NATIVE_NETWORK_REPORT": str(report),
                                             "HAOGOU_NATIVE_NETWORK_FIXTURE": str(fixture)})[0]
        if not result.get("passed"):
            raise RuntimeError("Native network regression failed: " + host + "; report: " + str(report))
        results[host] = result
    return {"passed": True, "session": str(session.root), "hosts": results}


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
