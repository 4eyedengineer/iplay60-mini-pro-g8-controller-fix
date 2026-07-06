#!/usr/bin/env bash
#
# apply.sh — build a patched vendor_boot for the Alldocube iPlay 60 mini Pro G8 fix.
#
# This runs on your PC and drives the tablet over `adb` (root required, e.g. Magisk).
# It is VERIFICATION-GATED and does NOT flash — it produces vendor_boot.PATCHED.img and
# prints the exact flash command for you to run deliberately.
#
# Requirements on PC: adb, python3, and the two tools/ scripts from this repo.
# Requirements on tablet: root, magiskboot (Magisk provides /data/adb/magisk/magiskboot),
#                         UNLOCKED bootloader. BACK UP FIRST.
#
# Usage:  ./apply.sh            (uses current slot's vendor_boot)
#
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ADB="${ADB:-adb}"
MB="/data/adb/magisk/magiskboot"
WORK="/data/local/tmp/g8fix"

echo ">> checking root + magiskboot on device"
$ADB shell 'su -c "test -x '"$MB"' && echo ok"' | grep -q ok || { echo "magiskboot not found — is Magisk installed?"; exit 1; }

SLOT=$($ADB shell 'su -c "getprop ro.boot.slot_suffix"' | tr -d '\r')
PART="/dev/block/by-name/vendor_boot${SLOT}"
echo ">> active slot: '${SLOT}'  partition: ${PART}"

echo ">> dumping current vendor_boot + saving pristine backup"
$ADB shell "su -c 'mkdir -p ${WORK}; dd if=${PART} of=${WORK}/vendor_boot.img bs=1M 2>/dev/null; chmod 644 ${WORK}/vendor_boot.img'"
$ADB pull ${WORK}/vendor_boot.img "${HERE}/vendor_boot.ORIGINAL.bak"
cp "${HERE}/vendor_boot.ORIGINAL.bak" "${HERE}/vendor_boot.img"
echo "   backup saved: vendor_boot.ORIGINAL.bak  (KEEP THIS for rollback)"
sha256sum "${HERE}/vendor_boot.ORIGINAL.bak"

echo ">> unpacking on device"
$ADB shell "su -c 'cd ${WORK} && ${MB} unpack vendor_boot.img >/dev/null 2>&1 && ls vendor_ramdisk/ramdisk.cpio dtb'"

echo ">> pulling dtb + upm6920-charger.ko for patching on PC"
$ADB shell "su -c 'chmod 644 ${WORK}/dtb; ${MB} cpio ${WORK}/vendor_ramdisk/ramdisk.cpio \"extract lib/modules/upm6920-charger.ko ${WORK}/upm.ko\" >/dev/null 2>&1; chmod 644 ${WORK}/upm.ko'"
$ADB pull ${WORK}/dtb    "${HERE}/dtb"
$ADB pull ${WORK}/upm.ko "${HERE}/upm6920-charger.ko"

echo ">> PATCH 1: dtb src_pdo_size 1->0"
python3 "${HERE}/tools/patch_dtb.py" "${HERE}/dtb" "${HERE}/dtb.patched"
echo ">> PATCH 2: upm6920 boost 1.4A->2.15A"
python3 "${HERE}/tools/patch_ko.py"  "${HERE}/upm6920-charger.ko" "${HERE}/upm6920-charger.patched.ko"

echo ">> pushing patched blobs back + repacking on device"
$ADB push "${HERE}/dtb.patched"                  ${WORK}/dtb.new         >/dev/null
$ADB push "${HERE}/upm6920-charger.patched.ko"   ${WORK}/upm.new.ko      >/dev/null
$ADB shell "su -c 'cd ${WORK} && cp dtb.new dtb && ${MB} cpio vendor_ramdisk/ramdisk.cpio \"add 0644 lib/modules/upm6920-charger.ko ${WORK}/upm.new.ko\" >/dev/null 2>&1 && ${MB} repack vendor_boot.img vendor_boot.PATCHED.img >/dev/null 2>&1 && echo repacked'"

echo ">> ROUND-TRIP VERIFY: re-unpack patched image and pull blobs back to PC"
$ADB shell "su -c 'cd ${WORK} && rm -rf v && mkdir v && cd v && cp ../vendor_boot.PATCHED.img . && ${MB} unpack vendor_boot.PATCHED.img >/dev/null 2>&1 && chmod 644 dtb && ${MB} cpio vendor_ramdisk/ramdisk.cpio \"extract lib/modules/upm6920-charger.ko ${WORK}/v/vfy.ko\" >/dev/null 2>&1 && chmod 644 vfy.ko'"
$ADB pull ${WORK}/v/dtb    "${HERE}/dtb.roundtrip"    >/dev/null
$ADB pull ${WORK}/v/vfy.ko "${HERE}/ko.roundtrip"     >/dev/null
python3 - "${HERE}/dtb.roundtrip" "${HERE}/ko.roundtrip" <<'PY'
import sys, struct
dtb = open(sys.argv[1], 'rb').read()
ko  = open(sys.argv[2], 'rb').read()
# dtb: find aw35615,src_pdo_size and confirm value == 0
b = dtb; base = b.find(b'\xd0\x0d\xfe\xed'); assert base >= 0
os_ = base + struct.unpack('>I', b[base+8:base+12])[0]
ss  = base + struct.unpack('>I', b[base+12:base+16])[0]
def cstr(o): return b[o:b.index(b'\x00', o)].decode('latin1')
p = os_; ok_dtb = False
while p < ss:
    tok = struct.unpack('>I', b[p:p+4])[0]; p += 4
    if tok == 1: p += (len(cstr(p))+1+3) & ~3
    elif tok == 3:
        ln = struct.unpack('>I', b[p:p+4])[0]; no = struct.unpack('>I', b[p+4:p+8])[0]; p += 8
        if cstr(ss+no) == 'aw35615,src_pdo_size':
            ok_dtb = (b[p:p+4] == b'\x00\x00\x00\x00')
        p += (ln+3) & ~3
    elif tok == 9: break
print(f"  dtb  src_pdo_size == 0 : {'PASS' if ok_dtb else 'FAIL'}")
ok_ko = ko.count(bytes.fromhex('d4008052')) >= 1 and ko.count(bytes.fromhex('74008052')) == 0
print(f"  ko   boost == 2.15A    : {'PASS' if ok_ko else 'FAIL'}")
sys.exit(0 if (ok_dtb and ok_ko) else 1)
PY
$ADB pull ${WORK}/vendor_boot.PATCHED.img "${HERE}/vendor_boot.PATCHED.img" >/dev/null
echo "   patched image: ${HERE}/vendor_boot.PATCHED.img"
sha256sum "${HERE}/vendor_boot.PATCHED.img"

cat <<EOF

============================================================
Patched image built and verified. NOTHING HAS BEEN FLASHED.

To flash (do this deliberately, keep the backup safe):
  $ADB shell "su -c 'dd if=${WORK}/vendor_boot.PATCHED.img of=${PART} bs=1M; sync'"
  $ADB shell "su -c 'sha256sum ${PART}'"    # must equal the PATCHED sha above
  $ADB reboot

To roll back:
  $ADB push vendor_boot.ORIGINAL.bak ${WORK}/orig.img
  $ADB shell "su -c 'dd if=${WORK}/orig.img of=${PART} bs=1M; sync'"
  (or: fastboot flash vendor_boot vendor_boot.ORIGINAL.bak)
============================================================
EOF
