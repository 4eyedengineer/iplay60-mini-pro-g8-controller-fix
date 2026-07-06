# Fix: USB-C controller won't connect on Alldocube iPlay 60 mini Pro

Got a **GameSir G8 Galileo** (or similar USB-C controller) that just **flashes white↔green and never connects** unless you feed power into the controller's passthrough port? On the **Alldocube iPlay 60 mini Pro** (Helio G99 / MT6789) that's a firmware bug, not a broken controller — and it's fixable.

**The fix is changing one byte** in the tablet's `vendor_boot` partition. After it, the controller connects **untethered, every time.**

- ✅ Fixes: controller connects reliably with no external power
- ✅ Does **not** affect normal charging
- ❌ Does **not** enable "charge while playing" through the controller — that's impossible on this tablet ([why](#faq))

> **What causes it:** with a non-PD controller attached, the tablet's Type-C chip keeps trying to run a USB Power-Delivery negotiation, fails, and cuts power to the controller about once a second, so it reboots forever. The fix tells the tablet to stop doing that and just supply plain 5 V. [Full technical writeup →](docs/analysis.md)

---

## ⚠️ Read this first

- This flashes a system partition. It **requires unlocking the bootloader, which ERASES everything on the tablet.** Back up your data first.
- Your tablet must be an **Alldocube iPlay 60 mini Pro (model T812)**. Don't run this on any other device.
- You do this at your own risk. It's low-risk *as procedures go* (one byte, one partition, fully reversible with a backup), but a wrong step on the wrong device can brick it.
- You do **not** need root/Magisk. You **do** need to unlock the bootloader.

---

## Part A — Simple instructions (for a person)

**You'll need:** a Windows/Mac/Linux computer, a USB-C cable, and about 30 minutes.

### 1. Install the tools on your computer
Download **Android platform-tools** (gives you `adb` and `fastboot`): https://developer.android.com/tools/releases/platform-tools — unzip it somewhere you can find.

### 2. Turn on Developer options on the tablet
Settings → About tablet → tap **Build number** 7 times. Then Settings → System → **Developer options** and enable **OEM unlocking** and **USB debugging**.

### 3. Unlock the bootloader — ⚠️ THIS WIPES THE TABLET
Back up anything you care about first. Then, with the tablet plugged into the computer, open a terminal in the platform-tools folder and run:
```
adb reboot bootloader
fastboot flashing unlock
```
Follow the on-screen prompt on the tablet (Volume keys to select **Unlock / Yes**, Power to confirm). The tablet wipes and reboots. Redo step 2 (Developer options) after it restarts.

### 4. Get the tablet's `vendor_boot.img`
Download the official Alldocube firmware for the iPlay 60 mini Pro (from Alldocube's support/download page or a reputable mirror). Unzip it; inside is a file named **`vendor_boot.img`** (sometimes `vendor_boot-verified.img`). Copy it into your platform-tools folder.

### 5. Patch it (one byte)
Make sure you have **Python 3** installed. Download **`tools/patch_dtb.py`** from this repo into the same folder, then run:
```
python3 patch_dtb.py vendor_boot.img vendor_boot.patched.img
```
It prints `found aw35615,src_pdo_size … -> patched to 0x00000000`. That's it.

### 6. Flash it
```
adb reboot bootloader
fastboot flash vendor_boot vendor_boot.patched.img
fastboot reboot
```
> If `fastboot flash vendor_boot` says the partition isn't found, reboot to **fastbootd** instead: `fastboot reboot fastboot`, then run the `fastboot flash` line again.

### 7. Test
Plug in the controller with **no** charger. The logo should go **solid green** and stay. Unplug/replug a few times — it should connect every time. Done. 🎉

**To undo everything:** `fastboot flash vendor_boot vendor_boot.img` (the original, unpatched file). Nothing else was changed.

<details>
<summary><b>Optional: extra inrush headroom (advanced, needs repacking)</b></summary>

The reference device also carries a second one-byte patch that raises the controller's power ceiling (1.4 A → 2.15 A) for a cleaner cold-start. The device-tree patch above is the actual cure and is enough on its own; this is belt-and-suspenders. It lives *inside* the compressed ramdisk, so it needs an unpack/repack — see **[`apply.sh`](apply.sh)** and **[`tools/patch_ko.py`](tools/patch_ko.py)**, which do both patches with round-trip verification. Only bother if the simple fix ever misses the very first plug.
</details>

---

## Part B — For an AI assistant doing this on the user's behalf

If you're an LLM/agent (e.g. Claude Code with a PC shell + `adb`/`fastboot`), here is a precise, decision-gated procedure. **Assume the user has NOT rooted and may not have unlocked.** Do not skip the confirmation gates — unlocking wipes the device.

### Preconditions to establish
1. Confirm the device model is **Alldocube iPlay 60 mini Pro (T812)**: `adb shell getprop ro.product.model` (expect `T812`) and `getprop ro.product.board`/`ro.hardware` (MT6789). **If it doesn't match, STOP** — offsets and the whole fix are device-specific.
2. Confirm bootloader unlock state: `adb reboot bootloader` then `fastboot getvar unlocked` (expect `yes`). If `no`, you must guide the user through unlocking — **this erases all user data; get explicit, informed consent and have them back up first.** Unlock: `fastboot flashing unlock` (the user must physically confirm on-device).

### Obtain the stock `vendor_boot.img`
- **Preferred (no root):** have the user download the official T812 firmware package and point you at the extracted `vendor_boot.img`. Use the build that matches what's installed.
- **If the device happens to be rooted:** dump the live one instead: `adb shell su -c 'dd if=/dev/block/by-name/vendor_boot$(getprop ro.boot.slot_suffix) of=/data/local/tmp/vb.img'` then `adb pull`. This guarantees a build match.
- **Always** keep a byte-exact copy as the rollback image and record its SHA-256.

### Apply the fix (device-tree patch — the cure)
The target lives in the **uncompressed** dtb section, so patch the raw image directly (no unpack needed):
```
python3 tools/patch_dtb.py vendor_boot.img vendor_boot.patched.img
```
`patch_dtb.py` walks the FDT, finds property **`aw35615,src_pdo_size`** under node `/soc/i2c@…/aw35615@22`, asserts its value is `0x00000001`, and sets it to `0x00000000`. It refuses to run if the value isn't 1 (guards against wrong/again-patched images). Verify: the output must be exactly **one byte different** and the **same size** as the input (`cmp -l` → 1 line; sizes equal).

> Optional second patch (`tools/patch_ko.py`, boost ILIM 1.4 A→2.15 A) lives inside the gzip ramdisk and requires unpack/repack; `apply.sh` automates both with verification. It is **not** required — apply only if the user reports the first plug occasionally misses.

### Flash and verify
```
adb reboot bootloader
fastboot flash vendor_boot vendor_boot.patched.img     # if "partition not found": fastboot reboot fastboot, retry
fastboot reboot
```
If the device is rooted you may instead `dd` the patched image to `/dev/block/by-name/vendor_boot<slot>` and **verify the readback SHA-256 equals the patched image** before rebooting.

### Confirm the fix at runtime
Have the user connect the controller with **no** passthrough power, then check (root not required for most of these; use `adb shell` — `su` only if available):
- `adb shell 'cat /sys/class/tcpc/type_c_port0/caps_info'` → **`local_src_cap` section is now empty** (no source PDOs). This is the proof the patch is live.
- `adb shell 'dmesg | grep -iE "PD_NO_CONTRACT|source vbus"'` (needs root) → **silent** (no teardown loop). If not rooted, rely on the physical symptom instead.
- `adb shell 'lsusb | grep 3537'` → controller present as `3537:0108`, and it **stays** (solid green LED).
- Ask the user to unplug/replug several times; every attempt should connect.

### Rollback
`fastboot flash vendor_boot <original-unpatched-vendor_boot.img>` (or `dd` the backup). No other partition is touched.

### Notes for the agent
- Byte offsets differ per firmware build; **always locate by name/pattern** (the provided tools do), never hardcode.
- Modules/dtb are unsigned on this platform and both patches are value-only, so nothing needs re-signing and module vermagic/CRCs are unchanged.
- This procedure was developed and verified on a rooted unit via `dd`; the fastboot path is the conventional flow for an unlocked device but validate each step's output as you go rather than assuming.

---

## FAQ

**Can I charge the tablet while playing, through the controller's passthrough port?**
No — not on this tablet, and no software change fixes it. Charging while hosting a controller needs a USB-PD *power-role swap* plus bidirectional charge-while-host hardware that budget MediaTek tablets don't have. (This fix also intentionally disables the tablet's PD *source* role, which is what stops the bug.) Charging works normally when you plug a charger **straight into the tablet** with no controller. Practical workflow: **play untethered, charge between sessions.** [Details in the analysis.](docs/analysis.md#charge-while-playing)

**Will this break charging?**
No. The patch only touches the *source* power profile (used to power the controller). The *sink* profile (used for charging) is untouched.

**Is my controller broken?**
Almost certainly not — this affects any non-PD USB-C controller on this tablet. A phone will read the same controller fine.

## How it works / credits
Full reverse-engineering writeup, dmesg evidence, and disassembly: **[docs/analysis.md](docs/analysis.md)**. Diagnosed by reverse-engineering the stock `vendor_boot`. Not affiliated with Alldocube, GameSir, or MediaTek. MIT-licensed; provided as-is.
