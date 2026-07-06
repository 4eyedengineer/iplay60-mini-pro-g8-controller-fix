#!/usr/bin/env python3
"""
patch_ko.py — raise the UPM6920 OTG boost current ceiling in upm6920-charger.ko.

In upm6920_set_boost_ilmt the driver rounds a 1.5A boost request DOWN to
register code 3 (= 1.4A). This changes the instruction that assigns code 3
for that request band to assign code 6 (= 2.15A) instead.

    mov w20, #3   ->   mov w20, #6
    74 00 80 52        d4 00 80 52   (little-endian AArch64 MOVZ w20,#imm)

By default it patches by locating the exact 4-byte instruction; pass --offset
to force a specific file offset (this build: 0x5e98). Value-only change: the
module's vermagic and symbol CRCs are unchanged, so MODVERSIONS is a non-issue.

Usage:
    python3 patch_ko.py <ko-in> <ko-out> [--offset 0x5e98]
"""
import sys

ORIG = bytes.fromhex("74008052")   # mov w20, #3
NEW  = bytes.fromhex("d4008052")   # mov w20, #6

def main():
    args = sys.argv[1:]
    if len(args) < 2:
        raise SystemExit(__doc__)
    inp, outp = args[0], args[1]
    forced = None
    if "--offset" in args:
        forced = int(args[args.index("--offset") + 1], 0)

    data = bytearray(open(inp, 'rb').read())

    if forced is not None:
        offs = [forced]
    else:
        offs = []
        i = data.find(ORIG)
        while i != -1:
            offs.append(i)
            i = data.find(ORIG, i + 1)
        if len(offs) != 1:
            raise SystemExit(
                f"found {len(offs)} candidate sites for the instruction; "
                f"disassemble upm6920_set_boost_ilmt and pass --offset explicitly. "
                f"candidates: {[hex(o) for o in offs]}")

    off = offs[0]
    if data[off:off+4] != ORIG:
        raise SystemExit(f"bytes at {off:#x} are {data[off:off+4].hex()}, not {ORIG.hex()} — aborting")
    data[off:off+4] = NEW
    print(f"patched offset {off} (0x{off:x}): {ORIG.hex()} -> {NEW.hex()}  (boost 1.4A -> 2.15A)")
    open(outp, 'wb').write(data)
    print(f"wrote {outp} ({len(data)} bytes, size unchanged)")

if __name__ == "__main__":
    main()
