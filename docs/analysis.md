# Reverse-engineering notes

## Environment

- `magiskboot` (from Magisk on-device) to unpack/repack `vendor_boot` (header v4, gzip ramdisk).
- `capstone` + `pyelftools` on Python 3.11 for AArch64 disassembly of the `.ko` (which is an
  unstripped `ELF64 relocatable`, so it keeps a symbol table).
- Kernel is GKI `5.10.198-android12-9`; `/proc/config.gz` is present. Key config:
  `CONFIG_MODULE_SIG` **not set** (unsigned modules → patched `.ko` loads),
  `CONFIG_MODVERSIONS=y` (irrelevant to value-only binary patches — vermagic/CRCs unchanged).
- The charger/TCPC drivers are **loadable modules in the `vendor_boot` first-stage ramdisk**
  (`lib/modules/*.ko`), not built into the kernel Image — so no kernel rebuild is needed.

## Patch 1 — AW35615 tears down VBUS on `PD_NO_CONTRACT`

`dmesg` during the fault, one ~1 s cycle (module `aw35615_whole.ko`, function `handle_core_event`):

```
[AW35615] platform_set_pps_voltage 396: enable vbus
[AW35615] handle_core_event 1409: PD_STATE_CHANGED=0xa, PE_ST=6   (PE_SRC_Startup)
[AW35615] ...                                        PE_ST=7,8    (Send_Capabilities/Discovery)
[AW35615] handle_core_event 1445: PD_NO_CONTRACT=0x9, PE_ST=10
[AW35615] platform_set_pps_voltage 391: disable vbus
[MUSB] musb_root_disconnect: host disconnect (a_host)
```

The partner (controller) advertises **no** PD (`caps_info` remote_src/snk_cap empty,
`supports_usb_power_delivery = no`, `power_operation_mode = 1.5A`). A spec-compliant Type-C
source should fall back to Type-C Current and keep VBUS; this driver hard-resets and cuts VBUS.

Rather than patch the 2,284-byte `handle_core_event` PD state machine (shared with sink/charging
PD — risky), the fix removes the *source-PD advertising* entirely so that engine never runs. The
AW35615 device-tree node exposes the PDO config:

```
/soc/i2c@1101a000/aw35615@22:
    aw35615,src_pdo_size = <1>;   # source PDOs the tablet offers   ← set to 0
    aw35615,snk_pdo_size = <1>;   # sink PDOs (charging)            ← untouched
```

Setting `src_pdo_size = 0` → no `Source_Capabilities` sent → port stays a plain Type-C 5 V source
→ controller enumerates and holds. Charging (sink PDO) is unaffected. This is the primary fix.

Runtime confirmation of *why* a live workaround is impossible: writing `sink` to
`/sys/class/typec/port0/power_role` returns error (rc=1) — a PD power-role swap needs an existing
PD contract, which no longer exists once source-PD is off. (This is also why "charge while playing"
is unreachable — see README.)

## Patch 2 — UPM6920 boost ILIM rounds 1.5 A down to a 1.4 A ceiling

Disassembly of `upm6920_set_boost_ilmt` (module `upm6920-charger.ko`, `.text` vaddr `0x4db8`).
`w1`/`w20` is the requested boost current in µA (runtime log: `otg curr = 1500000`). It maps µA to
a 3-bit register code written to reg `0x0A`, mask `0x07`:

```
requested µA        reg code   chip boost limit
< 750000               0        0.50 A
750000 – 1200000       1        0.75 A
1200000 – 1400000      2        1.20 A
1400000 – 1650000      3        1.40 A   ← 1,500,000 lands here
1650000 – 1870000      4        1.65 A
1870000 – 2150000      5        1.875 A
2150000 – 2450000      6        2.15 A
>= 2450000             7        2.45 A
```

The specific instruction that assigns code 3 for the 1.4–1.65 A band (which includes 1.5 A) is at
`.text` vaddr `0x4e98` (file offset `0x5e98`):

```
0x4e98: mov w20, #3        ; bytes 74 00 80 52  (MOVZ w20, #3)
```

Changing the immediate to `#6` writes register code 6 = **2.15 A**, giving headroom for the
controller's cold-start inrush so VBUS doesn't sag. This is a helper for reliability; Patch 1 is the
actual cure.

```
0x4e98: mov w20, #6        ; bytes d4 00 80 52  (MOVZ w20, #6)
```

## Charge-while-playing

Why "charge the tablet while it hosts the controller" is unreachable on this hardware, in short:

- A single USB-C port drives VBUS from exactly one side. To charge while hosting, the tablet must
  become the power **sink** while staying the data **host**. The only standard mid-session mechanism
  for that on USB-C is a PD **power-role swap (PR_SWAP)**.
- PR_SWAP requires an active PD contract on both ends. The G8 passthrough *is* real USB-PD (9 V/3 A),
  so the controller side is fine — but the tablet needs (a) active source-PD, (b) PR_SWAP firmware,
  and (c) a bidirectional charge-while-host PMIC path.
- Budget MediaTek (MT6789) platforms lack (b)/(c): `mtk_pd_adapter` implements only sink-mode PD,
  and the vendor spec lists OTG and charging as separate, non-concurrent features. Patch 1 also
  removes (a) by design (that's the fix).
- Empirically: with the fix live, writing `sink` to `/sys/class/typec/port0/power_role` returns
  error (no PD contract to swap). Confirmed dead end.

Net: no software change delivers charge-while-play on this tablet. Charge directly (charger into the
tablet, no controller) — that path is unaffected.

## Verification method (do this before flashing)

1. After repack, **re-unpack the patched `vendor_boot`** into a fresh dir.
2. Extract `upm6920-charger.ko` from its ramdisk and confirm offset `0x5e98` == `d4 00 80 52`.
3. Confirm the patched `dtb` byte for `src_pdo_size` == `00`.
4. Compare SHA-256 of the flash target's readback to the patched image after `dd`.
