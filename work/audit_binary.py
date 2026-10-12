import argparse
import bisect
import json
import pathlib
import re
import struct
import subprocess

import capstone
import lief

SOURCE = pathlib.Path(__file__).resolve().parent / "private/backup-6.25.1.11973/SogouInput.app/Contents/MacOS/SogouInput"


class Audit:
    def __init__(self, source=SOURCE):
        self.fat = lief.MachO.parse(str(source))
        self.binary = next(b for b in self.fat if str(b.header.cpu_type).endswith("ARM64"))
        output = subprocess.check_output(["nm", "-arch", "arm64", "-n", str(source)], text=True)
        self.symbols = {}
        self.functions = {}
        for line in output.splitlines():
            match = re.match(r"([0-9a-f]+) ([a-zA-Z]) (.*)", line)
            if match:
                address = int(match[1], 16)
                self.symbols.setdefault(address, match[3])
                if match[2] in "tT":
                    self.functions[match[3]] = address
        self.addresses = sorted(set(self.functions.values()))
        self.md = capstone.Cs(capstone.CS_ARCH_ARM64, capstone.CS_MODE_LITTLE_ENDIAN)
        self.md.detail = True

    def read(self, address, count):
        try:
            return bytes(self.binary.get_content_from_virtual_address(address, count))
        except Exception:
            return b""

    def literal(self, address):
        section = next((s for s in self.binary.sections if s.virtual_address <= address < s.virtual_address+s.size), None)
        if section is None:
            return ""
        if section.name == "__cfstring":
            data = self.read(address, 32)
            if len(data) != 32:
                return ""
            _, _, pointer, size = struct.unpack("4Q", data)
            if 0 < size < 180:
                backing = next((s for s in self.binary.sections if s.virtual_address <= pointer < s.virtual_address+s.size), None)
                unicode = backing is not None and backing.name == "__ustring"
                value = self.read(pointer, size*(2 if unicode else 1)).decode("utf-16le" if unicode else "utf-8", "replace")
                if re.search(r"Library/|Sogou|SGOff|sogou|sgoff|key[A-Z]|InputMethod|MMKV|SGKernel|[Pp]ath|[Ss]kin|[Cc]ursor|[\u4e00-\u9fff]", value) or (len(value)<80 and value.startswith(("-","%"))):
                    return json.dumps(value, ensure_ascii=False)
                return "[string literal]"
        if section.name in ("__cstring", "__objc_methname", "__objc_classname"):
            value = self.read(address, min(180, section.virtual_address+section.size-address)).split(b"\0")[0].decode("utf-8", "replace")
            if section.name != "__cstring" or re.search(r"Library/|Sogou|SGOff|sogou|sgoff|key[A-Z]|InputMethod|MMKV|SGKernel|[Pp]ath|[Ss]kin|[Cc]ursor", value):
                return json.dumps(value, ensure_ascii=False)
            return "[string literal]"
        return self.symbols.get(address, "")

    def disassemble(self, name, limit=250):
        address = self.functions[name]
        index = bisect.bisect_right(self.addresses, address)
        end = self.addresses[index] if index < len(self.addresses) else address+1024
        print(f"\n{name} {address:#x} size={end-address}")
        regs = {}
        for i, insn in enumerate(self.md.disasm(self.read(address, end-address), address)):
            if i >= limit:
                print("[remaining instructions omitted]")
                break
            note = ""
            ops = insn.operands
            if insn.mnemonic in ("adrp", "adr") and len(ops)==2:
                regs[ops[0].reg] = ops[1].imm
            elif insn.mnemonic == "add" and len(ops)==3 and ops[1].reg in regs and ops[2].type==capstone.arm64.ARM64_OP_IMM:
                value = regs[ops[1].reg]+ops[2].imm
                regs[ops[0].reg] = value
                note = self.literal(value)
            elif insn.mnemonic == "ldr" and len(ops)==2 and ops[1].type==capstone.arm64.ARM64_OP_MEM and ops[1].mem.base in regs:
                value = regs[ops[1].mem.base]+ops[1].mem.disp
                raw = self.read(value,8)
                if len(raw)==8:
                    pointer = struct.unpack("Q",raw)[0]
                    regs[ops[0].reg] = pointer
                    note = self.literal(pointer) or self.symbols.get(value, "")
            elif insn.mnemonic in ("b", "bl") and len(ops)==1:
                note = self.symbols.get(ops[0].imm, "")
            print(f"{insn.address:#x}: {insn.mnemonic:8} {insn.op_str:40} {note}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("names", nargs="*")
    parser.add_argument("--match")
    parser.add_argument("--limit", type=int, default=250)
    parser.add_argument("--binary", type=pathlib.Path, default=SOURCE)
    args = parser.parse_args()
    audit = Audit(args.binary)
    if args.match:
        for name, address in audit.functions.items():
            if re.search(args.match,name): print(hex(address),name)
    for name in args.names:
        audit.disassemble(name,args.limit)


if __name__ == "__main__":
    main()
