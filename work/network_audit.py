import bisect
import collections
import hashlib
import json
import re
import struct

from audit_binary import Audit
import core_integrity
import project


WAIT = re.compile(r"^_(dispatch_(sync|barrier_sync|async_and_wait|group_wait|semaphore_wait)|pthread_cond(_timed)?wait|semaphore_wait)$|^__ZNSt3__1(17__assoc_sub_state(4wait|10__sub_wait)|18condition_variable(4wait|15__do_timed_wait))")
TRANSPORT = re.compile(r"objc_msgSend\$(dataTaskWith|downloadTaskWith|uploadTaskWith|webSocketTaskWith|initWithRequest:delegate|connectionWithRequest:delegate|initWithURLRequest:|sendSynchronousRequest:|sendAsynchronousRequest:|dataWithContentsOfURL:|initWithContentsOfURL:|loadRequest:|loadHTMLString:|openURL:)|^_(CFNetwork|CF(Read|Write)Stream|CFStream|CFHTTP|CFHost|CFSocket|SCNetwork|connect$|connectx$|getaddrinfo$|gethostby|sendto$|sendmsg$|nw_connection|nw_endpoint|res_n?query|DNSService|curl_|SSL_connect)|^__ZN11networkbase.*Create")


def inventory(path):
    audit = Audit(path)
    section = audit.binary.get_section("__stubs")
    indirect = list(audit.binary.dynamic_symbol_command.indirect_symbols)
    symbols = dict(audit.symbols)
    for index in range(section.size // section.reserved2):
        symbols[section.virtual_address + index * section.reserved2] = indirect[section.reserved1 + index].name
    names = {v: k for k, v in audit.functions.items()}
    text = audit.binary.get_section("__text")
    rows = []
    for index, (instruction,) in enumerate(struct.iter_unpack("<I", bytes(text.content))):
        if instruction & 0x7c000000 != 0x14000000:
            continue
        pc = text.virtual_address + index * 4
        relative = instruction & 0x03ffffff
        if relative & (1 << 25):
            relative -= 1 << 26
        target = symbols.get(pc + relative * 4, "")
        kind = "wait" if WAIT.search(target) else "transport" if TRANSPORT.search(target) else None
        if not kind:
            continue
        owner = audit.addresses[bisect.bisect_right(audit.addresses, pc) - 1]
        rows.append({"caller": names[owner], "offset": pc - owner, "target": target, "kind": kind})
    return sorted(rows, key=lambda row: (row["caller"], row["offset"]))


def site_key(row):
    return (row["caller"], row["offset"], row["target"], row["kind"])


def verify():
    core_integrity.verify_baseline()
    review = json.loads((project.ROOT / "network_review.json").read_text())
    paths = {"main": core_integrity.SOURCE / "Contents/MacOS/SogouInput",
             "settings": core_integrity.SOURCE / "Contents/SogouPreference.app/Contents/MacOS/SogouPreference"}
    report = {"base_version": project.CONFIG["base_version"], "hosts": {},
              "scope": "direct ARM64 calls and tail calls to enumerated HTTP, reachability, external-navigation and wait APIs in both pinned native executables",
              "limitations": ["indirect, virtual and general objc_msgSend edges are not a complete call graph",
                              "symbol-owner boundaries may include stripped third-party functions",
                              "local inference, learning, cache and input-state locks are retained",
                              "does not replace real system-client switching or long-term delegated traffic verification"]}
    for host, path in paths.items():
        rows = inventory(path)
        expected = review["hosts"][host]
        if {site_key(r) for r in rows} != {site_key(r) for r in expected} or len(rows) != len(expected):
            raise RuntimeError("Unreviewed native network/wait site in " + host)
        if any(not r.get("disposition") or r["disposition"] == "unreviewed" for r in expected):
            raise RuntimeError("A native network/wait site still needs review")
        report["hosts"][host] = {"sites": len(rows), "kinds": dict(collections.Counter(r["kind"] for r in rows)),
                                 "dispositions": dict(collections.Counter(r["disposition"] for r in expected))}
    report["review_sha256"] = hashlib.sha256((project.ROOT / "network_review.json").read_bytes()).hexdigest()
    report["passed"] = True
    return report


if __name__ == "__main__":
    report = verify()
    path = project.ROOT / "build/network-audit.json"
    path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report, ensure_ascii=False, indent=2))
