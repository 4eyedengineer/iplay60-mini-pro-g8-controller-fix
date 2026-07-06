#!/usr/bin/env python3
"""
patch_dtb.py — set aw35615,src_pdo_size = 0 in a device tree blob.

Locates the property by walking the FDT (does NOT rely on a hardcoded offset,
so it is safe across firmware builds), verifies the current value is 1, and
flips the u32 to 0. Total size is unchanged.

Usage:
    python3 patch_dtb.py <dtb-in> <dtb-out>

The input is the `dtb` file produced by `magiskboot unpack vendor_boot.img`.
Some vendor dtbs have a small prefix before the FDT magic (0xd00dfeed);
this script scans for the magic, so that's handled automatically.
"""
import sys, struct

PROP = b"aw35615,src_pdo_size"

def u32(b, off): return struct.unpack('>I', b[off:off+4])[0]

def find_fdt_base(raw):
    for i in range(0, len(raw) - 4):
        if raw[i:i+4] == b'\xd0\x0d\xfe\xed':
            return i
    raise SystemExit("no FDT magic (0xd00dfeed) found")

def cstr(raw, base):
    end = raw.index(b'\x00', base)
    return raw[base:end].decode('latin1')

def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    raw = bytearray(open(sys.argv[1], 'rb').read())
    base = find_fdt_base(raw)
    off_struct  = base + u32(raw, base + 8)
    off_strings = base + u32(raw, base + 12)

    p = off_struct
    hits = []
    while p < off_strings:
        tok = u32(raw, p); p += 4
        if tok == 1:                      # FDT_BEGIN_NODE
            ln = len(cstr(raw, p)) + 1
            p += (ln + 3) & ~3
        elif tok == 2:                    # FDT_END_NODE
            pass
        elif tok == 3:                    # FDT_PROP
            plen = u32(raw, p); nameoff = u32(raw, p + 4); p += 8
            name = cstr(raw, off_strings + nameoff)
            if name == PROP.decode() and plen == 4:
                hits.append(p)            # p = value offset
            p += (plen + 3) & ~3
        elif tok == 4:                    # FDT_NOP
            pass
        elif tok == 9:                    # FDT_END
            break
        else:
            raise SystemExit(f"bad FDT token {tok} at {p-4:#x}")

    if not hits:
        raise SystemExit(f"property {PROP.decode()!r} not found — wrong dtb?")
    for voff in hits:
        cur = raw[voff:voff+4]
        print(f"found {PROP.decode()} at file offset {voff} (0x{voff:x}) = 0x{cur.hex()}")
        if cur != b'\x00\x00\x00\x01':
            raise SystemExit(f"  unexpected value {cur.hex()} (expected 00000001) — aborting, verify manually")
        raw[voff:voff+4] = b'\x00\x00\x00\x00'
        print(f"  -> patched to 0x{raw[voff:voff+4].hex()}")

    open(sys.argv[2], 'wb').write(raw)
    print(f"wrote {sys.argv[2]} ({len(raw)} bytes, size unchanged)")

if __name__ == "__main__":
    main()
