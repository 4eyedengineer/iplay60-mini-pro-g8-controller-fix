# Fixing USB-C controller "flashing / won't connect" on Alldocube iPlay 60 mini Pro (Helio G99 / MT6789)

**TL;DR** — A USB-C game controller (GameSir G8 Galileo) that flashes white→green and never connects unless you feed it external "passthrough" power is **not** a broken controller. On this tablet it's a firmware bug: the tablet's **AW35615 USB Type-C port controller runs a USB-PD *source* negotiation** against a controller that speaks no PD, fails to form a contract, **hard-resets and drops VBUS about once a second**, so the controller reboots forever and never enumerates.

The fix is two small **binary patches to the `vendor_boot` image**. The important one flips a single device-tree property that disables the tablet's PD *source* advertising, so the port stays a plain Type-C 5 V source and the controller enumerates and holds. Result: **the controller works untethered, reliably, every time.**

> Charging is unaffected (it uses a separate sink PDO). "Charge while playing" through the controller's passthrough is a *different* problem and is **not solvable** on this class of tablet — see [the FAQ](#charge-while-playing-not-possible-on-this-tablet).

---

## Device / firmware this was verified on

| | |
|---|---|
| Tablet | Alldocube iPlay 60 mini Pro (model **T812**) |
| SoC | MediaTek Helio G99 (**mt6789** / mt8781) |
| OS | Android 14 (verified on a TrebleDroid GSI; the **kernel/vendor is stock Alldocube**) |
| Kernel | `5.10.198-android12-9` (GKI), modules **unsigned** (`CONFIG_MODULE_SIG` not set) |
| Type-C PC | **Awinic AW35615** TCPC @ i2c `1101a000:0x22` |
| Charger IC | Unisemipower **UPM6920** @ i2c `11017000:0x6a` |
| Controller | GameSir G8 Galileo (USB VID:PID `3537:0108`), plain USB HID (no USB-PD) |

> ⚠️ **The byte offsets below are specific to this exact firmware build.** On any other build/device they *will* differ. Do not blindly apply offsets — verify by disassembly/FDT parse as shown. This is a reverse-engineering writeup, not a one-click flashable.

---

## Symptom

- Controller plugged into the tablet with **no external power** → GameSir logo LED **flashes white↔green** ~1 Hz, "M" LED blinks, controller never registers. Works maybe 5 % of the time.
- Plug a charger into the controller's **passthrough** port → controller connects fine.
- The controller itself is healthy (a phone reads it normally).

## Root cause

With the controller attached and no passthrough power, the tablet is the USB **host** and **sources 5 V VBUS**. Kernel log (`dmesg`) during the flashing shows a ~1 s loop:

```
[AW35615] platform_set_pps_voltage: enable vbus     → PolicyState 6→7→8→10
[AW35615] handle_core_event: PD_NO_CONTRACT=0x9, PE_ST=10
[AW35615] platform_set_pps_voltage: disable vbus    → source vbus = 0mv
[MUSB] musb_root_disconnect: host disconnect
... repeats ...
```

The AW35615 brings VBUS up, runs a **PD source policy engine** trying to negotiate a power contract, the controller (a non-PD device) never answers, the engine declares `PD_NO_CONTRACT`, **hard-resets and cuts VBUS**, then Type-C re-attaches and retries. The controller's MCU never gets stable 5 V long enough to boot and enumerate. External passthrough power sidesteps this by flipping the tablet into Accessory-Charger-Adapter (sink) mode, so the broken source-PD path never runs.

Confirming the partner speaks no PD:

```
/sys/class/typec/port0/port0-partner/supports_usb_power_delivery = no
/sys/class/typec/port0/power_operation_mode                       = 1.5A
# caps_info: remote_src_cap / remote_snk_cap are EMPTY
```

A correct Type-C source should just keep 5 V up when the partner isn't PD-capable. This driver tears VBUS down instead — that's the bug.

## The fix (two patches to `vendor_boot`)

### Patch 1 (the cure): disable PD *source* advertising via device tree

In the `vendor_boot` device tree, node `/soc/i2c@1101a000/aw35615@22`, set:

```
aw35615,src_pdo_size : 0x00000001  →  0x00000000
```

With **0** source PDOs, the tablet never sends `Source_Capabilities`, never runs the source-PD engine, and stays a plain Type-C 5 V source (Rp). VBUS holds steady, the controller enumerates and latches. Because this only touches the **source** PDO list, the **sink** PDO (`snk_pdo_size`, used for charging) is untouched — **charging is unaffected**.

### Patch 2 (helper): raise the OTG boost current ceiling

In `upm6920-charger.ko`, function `upm6920_set_boost_ilmt`, the framework requests 1.5 A of OTG boost but the driver's threshold ladder rounds it **down** to register code 3 = a **1.4 A** ceiling. That marginal ceiling lets the controller's cold-start inrush sag VBUS. Bump the register code:

```
mov w20, #3   (bytes 74 00 80 52)  →  mov w20, #6   (bytes d4 00 80 52)   # 1.4A → 2.15A
```

This alone only improves the odds (VBUS survives inrush → controller boots faster and sometimes wins the enumeration race). **Patch 1 is what makes it reliable**; Patch 2 is belt-and-suspenders and keeps VBUS clean during boot.

See [`docs/analysis.md`](docs/analysis.md) for the full disassembly of both functions and how the offsets were derived.

## Applying it

Prerequisites: **unlocked bootloader**, root (Magisk — includes `magiskboot`), and a way to run `adb`. **Back up first** and keep `fastboot` recovery ready. See [`apply.sh`](apply.sh) for a guided, verification-gated script. Outline:

1. Dump `vendor_boot` (current slot): `dd if=/dev/block/by-name/vendor_boot_a of=vendor_boot.img` — **save an untouched copy as your restore image.**
2. `magiskboot unpack vendor_boot.img` → gives `dtb` + `vendor_ramdisk/ramdisk.cpio`.
3. **Patch 1:** parse the FDT, find `aw35615,src_pdo_size`, flip its `u32` value `1→0` (see [`tools/patch_dtb.py`](tools/patch_dtb.py)).
4. **Patch 2:** extract `lib/modules/upm6920-charger.ko` from the cpio, find `mov w20,#3` in `upm6920_set_boost_ilmt` (`74 00 80 52`), change to `d4 00 80 52`, put it back (`magiskboot cpio ramdisk.cpio "add …"`).
5. `magiskboot repack vendor_boot.img` → patched image.
6. **Round-trip verify:** re-unpack the patched image and confirm both changes survived.
7. Flash: `dd if=vendor_boot.PATCHED.img of=/dev/block/by-name/vendor_boot_a`, `sync`, verify readback SHA-256, reboot.

## Verifying it worked

After reboot, with the controller connected and **no** passthrough power:

```
# source caps now empty (no source-PD):
cat /sys/class/tcpc/type_c_port0/caps_info      # local_src_cap has no entries
# no teardown loop in the log:
dmesg | grep -iE "PD_NO_CONTRACT|source vbus"    # silent
# controller enumerated and holding:
lsusb | grep 3537                                # Bus ... ID 3537:0108
cat /proc/bus/input/devices | grep -i gamesir    # GameSir-G8 present
```

Controller LED goes **solid green** and stays. Unplug/replug repeatedly — it connects every time.

## Reverting

Flash your saved untouched `vendor_boot` back with `dd` (or `fastboot flash vendor_boot`). No other partition is touched.

## Charge-while-playing: not possible on this tablet

The G8 passthrough is **real USB-PD** (9 V/3 A) and, to charge the tablet while it hosts the controller, the single USB-C port must swap from power-*source* to power-*sink* while staying data-*host*. On USB-C the only standard mechanism for that is a **PD power-role swap (PR_SWAP)**, which requires the host to have (a) active source-PD, (b) PR_SWAP firmware, and (c) a bidirectional charge-while-host PMIC path. Budget MediaTek tablets like this one lack (b) and (c) — MediaTek's PD adapter only implements sink-mode PD, and Alldocube's spec lists OTG and charging as separate, non-concurrent features. Patch 1 also removes (a). **No software change delivers charge-while-play on this hardware.** Play untethered; charge between sessions (charging directly into the tablet works normally).

## Why this is safe-ish

- Modules and the DTB are **unsigned** on this build, so patched blobs just load — no re-signing, no AVB fight beyond the already-orange verified-boot state on an unlocked device.
- Both patches are **value-only** edits (one DTB u32, one ARM64 immediate); module vermagic/CRCs are unchanged, so `CONFIG_MODVERSIONS` is a non-issue.
- Only `vendor_boot` is modified, and you keep a byte-exact backup + `fastboot`.

## Credits

Diagnosed and patched by reverse-engineering the stock `vendor_boot` (magiskboot + capstone/pyelftools). Not affiliated with Alldocube, GameSir, or MediaTek. Provided as-is; you flash at your own risk.
