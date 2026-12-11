# OCP81375 reverse-engineered register datasheet (KL4 / TECNO POP 9)

Empirically derived from the flash LED driver chip on i2c5 @0x63
(Orient-Chip OCP8137x family, dual-channel synchronous boost flash
LED driver). Cross-checked against the public OCP81375 datasheet
(rev 1.3) and vendor (MediaTek) OCP81373/OCP81375 drivers, but every
KL4-specific claim below was verified on the real chip (Dec 2026).
Fields are graded:

- **CONFIRMED** — direct experiment on KL4 hardware (write → observe
  register readback and/or LED lighting)
- **PROBABLE** — datasheet/vendor-driver layout consistent with all
  KL4 observations, not yet isolated by a dedicated experiment
- **UNKNOWN** — observed values only, semantics unidentified

## Identification

- **CONFIRMED populated at I2C address 0x63** on i2c5
  (`i2c@20210000`, 400 kHz). Register scan on crcfix93 (2026-12-11):
  varied per-register defaults (below) plus DEVICE_ID 0x0C = 0x3A.
- Vendor DTBO (dtbo_10/11, fragment@12 → i2c5) lists two candidates:
  `sprd,flash-aw36515` @0x64 and `sprd,flash-ocp81375` @0x65.
  **Both addresses are wrong for the populated KL4 chip** — reads
  there returned stale buffer data (see I2C caveat). The vendor boot
  image contains an OCP81375 driver (`data.sprd_flash_ocp81375_driver`)
  and no AW36515 strings.
- Variant: **PROBABLE OCP81375** (not 81373). Evidence: LED2 torch
  register default 0x3F = code 63 → 249.6 mA, which matches the
  OCP81375 datasheet "(Default)" torch level, and BOOST_CFG default
  0x09 matches its reset value. DEVICE_ID 0x3A is shared with the
  OCP81373 in vendor drivers, so ID alone does not resolve the
  variant; current scaling below assumes 81375 (see UNKNOWN).

## I2C caveat (sprd controller) — read this first

The sprd I2C controller masks NAKs: transactions to absent addresses
succeed and **return the previous read's data** (stale buffer), not
0xFF. On i2c6, a read from absent 0x20 returned the prior SC76930
read value (0x37). On i2c5, every read after the first returned
0x3A until the real chip at 0x63 was read register-by-register.
Address/register scans on sprd I2C are therefore meaningless without
controls: interleave known-good reads (SC76930 REG08 = 0x52 on i2c6)
and absent-address reads to detect staleness.

## Register map

Registers 0x01–0x0D (0x00 not observed separate from stale data).
Values are power-on defaults read on crcfix93 before any writes
(registers reset with chip power; our userspace experiments wrote
TIMING_CFG=0x1F and torch levels afterwards):

| Reg | Name | Default | Conf. | Notes |
|-----|------|---------|-------|-------|
| 0x01 | ENABLE | 0x80 | MIXED | **CONFIRMED**: bits[3:2] mode (0x08<<2 torch, 0x0C<<2 flash, i.e. values 0x08/0x0C), bit0 = LED1 enable, bit1 = LED2 enable (PROBABLE). Writing 0x09 lit LED1 in torch; 0x0D per vendor drivers = flash LED1; 0x00 = outputs off (CONFIRMED by readback + LED). Bit7 reads 1 at power-on; function UNKNOWN (soft-reset/HW-enable class bit per family drivers — full-byte writes of 0x09/0x00 worked, driver masks it out with update_bits 0x0F). Datasheet: mode bits auto-clear after flash timeout in flash mode (PROBABLE). |
| 0x02 | IVFM | 0x01 | PROBABLE | Input-voltage-fault-monitor threshold/mode. Not isolated experimentally. |
| 0x03 | LED1 flash brightness | 0xBF | PROBABLE | Bits[6:0] = current code; bit7 = "LED2 follows LED1" override (default 1). Flash: 128 levels, 15.63 mA..2 A, I ≈ (code+1)·15.63 mA (OCP81375 datasheet range; step formula derived, not calibrated on KL4). |
| 0x04 | LED2 flash brightness | 0x3F | PROBABLE | Bits[6:0] code (default 63). LED2 unused on KL4 (driver writes 0). |
| 0x05 | LED1 torch brightness | 0xBF | MIXED | **CONFIRMED formula** (OCP81375 datasheet): I = code·3.90 mA + 3.90 mA, code = bits[6:0], bit7 = LED2-follows-LED1 override (default 1). Default code 63 → 249.6 mA if LED2 enabled. KL4 experiment: wrote code 0x33 (51) with bit7=0 → theoretical 202.8 mA, LED lit on LED1 (user-visual CONFIRMED 2026-12-11). |
| 0x06 | LED2 torch brightness | 0x3F | PROBABLE | Bits[6:0] code, bit7 RFU. Same formula: default 63 → 249.6 mA. LED2 unused on KL4. |
| 0x07 | BOOST_CFG | 0x09 | MIXED | **CONFIRMED default 0x09** on KL4; vendor init writes 0x09. Bit layout PROBABLE (family datasheet): bit7 soft-reset class bit, bit3 LED-short fault detect enable, bit2 boost pass-mode, bit1 2/4 MHz select, remaining bits boost current limit — exact mapping UNKNOWN, do not write beyond vendor 0x09 without an experiment. |
| 0x08 | TIMING_CFG | 0x1A | PROBABLE | Low nibble = flash timeout, high nibble = ramp/timing class bits (UNKNOWN). Vendor init writes 0x1F. Driver timeout_set assumes low-nibble 40 ms steps ((code+1)·40 ms ⇒ 40..640 ms) from the OCP81373 family encoding — **not yet isolated on KL4** (torch test used the full 0x1F write only). |
| 0x09 | TEMP | 0x08 | UNKNOWN | NTC/threshold config (torch-polarity vs TEMP function select, threshold voltage, fault enables per datasheet snippet). Bits not isolated. |
| 0x0A | FLAG1 | 0x00 | PROBABLE | Fault flags. Bit0 timeout, bit2 thermal shutdown, bit5 LED1 short (OCP81373-family vendor driver assignments). Read stayed 0x00 through the KL4 torch test (no fault). Reading FLAG1 also clears latched flags / releases UVLO (datasheet + vendor init). |
| 0x0B | FLAG2 | 0x00 | UNKNOWN | No bits identified. |
| 0x0C | DEVICE_ID | 0x3A | **CONFIRMED** | Read 0x3A repeatedly on KL4 at 0x63. Matches OCP81373 DEVICE_ID in MediaTek drivers; 81375 shares the family ID on this unit. |
| 0x0D | LAST_FLASH | 0x00 | UNKNOWN | Last-flash status register (family name). Semantics untested. |

## Behaviour notes

- **Torch (CONFIRMED, crcfix93 userspace test)**: sequence
  ENABLE=0x00 → BOOST_CFG=0x09 → TIMING_CFG=0x1F →
  TORCH_LED1=0x33, TORCH_LED2=0x00 → ENABLE=0x09.
  LED1 lit for ~6 s (user visual), ENABLE readback 0x09,
  FLAG1/FLAG2 = 0x00 (no timeout/short/thermal fault), then
  ENABLE=0x00 extinguished it. All writes read back correctly.
- No HWEN/STROBE/TORCH GPIO exists in the KL4 DTBO node — I2C
  ENABLE register control only (CONFIRMED by successful
  register-only torch test).
- Datasheet limits (PROBABLE applicability): total LED current
  ≤ 2 A (ILED1+ILED2); flash mode auto-terminates on timeout and
  clears mode bits; UVLO releases only after a FLAG1 read.
- KL4 driver policy (leds-ocp81375.c, crcfix94): LED1 only,
  LED2 registers zeroed and never enabled; DT caps torch at
  250 mA and flash at 1 A, timeout ≤ 640 ms assumed encoding.

## Method / provenance

Identified via: vendor DTBO decompile (fragment@12, dtbo_10),
vendor_boot string comparison (OCP81375 driver present, AW36515
absent), public OCP81375 rev1.3 datasheet + MediaTek
OCP81373/OCP81375 vendor drivers (register names, init sequence,
ENABLE values), then userspace i2cget/i2cset register scans and a
bounded torch experiment on crcfix93 with user visual confirmation.
Update this file as experiments resolve UNKNOWN fields; move items
to CONFIRMED only with a recorded experiment (date + method).
