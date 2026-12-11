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
| 0x01 | ENABLE | 0x80 | MIXED | **CONFIRMED**: bits[3:2] mode (torch=0x08, flash=0x0C), bit0 = LED1 enable. Observed on KL4 (crcfix94 driver): 0x89 = torch+LED1 on, 0x8D = flash+LED1 on, 0x80 = off (brightness 0), 0x81 = after flash timeout. **CONFIRMED auto-clear**: after a timeout-terminated strobe the mode bits cleared themselves (0x8D→0x81) with no software write in between. Bit1 = LED2 enable (**CONFIRMED**: ENABLE=0x0A lit the front flash LED on KL4, userspace test 2026-12-11). Bit7 reads 1 in every observed state (power-on and after driver update_bits writes that preserve it); function UNKNOWN (soft-reset/HW-enable class bit per family drivers). |
| 0x02 | IVFM | 0x01 | PROBABLE | Input-voltage-fault-monitor threshold/mode. Not isolated experimentally. |
| 0x03 | LED1 flash brightness | 0xBF | MIXED | Bits[6:0] = code, bit7 = LED2-follows override (default 1). **CONFIRMED code path** (crcfix94 strobe): setting 500 mA quantized to 500160 µA in sysfs, reg03 read 0x9F (bit7 \| code 31) during strobe, persisted after. Absolute scaling I ≈ (code+1)·15.63 mA (128 levels, 15.63 mA..2 A) remains PROBABLE — derived from the datasheet range, no meter calibration; visible flash was unambiguously bright at code 31. |
| 0x04 | LED2 flash brightness | 0x3F | PROBABLE | Bits[6:0] code (default 63). LED2 unused on KL4 (driver writes 0). |
| 0x05 | LED1 torch brightness | 0xBF | CONFIRMED (code) | Bits[6:0] = current code, bit7 = LED2-follows-LED1 override (default 1, preserved by driver update_bits). **Driver sweep CONFIRMED code mapping** (crcfix94, 2026-12-11): brightness 1/8/16/32/48/64 → reg readback 0x80/0x87/0x8F/0x9F/0xAF/0xBF (bit7 \| code=level−1) with user-visible monotonic ramp. Absolute formula I = (code+1)·3.90 mA is the OCP81375 datasheet stated scaling (code 63 → 249.6 mA); visual ramp confirms ordering, absolute currents not meter-calibrated. Userspace test earlier: code 0x33 → LED lit. |
| 0x06 | LED2 torch brightness | 0x3F | MIXED | Bits[6:0] code, bit7 RFU. Same formula: default 63 → 249.6 mA. **CONFIRMED LED2 leg exists**: torch code 0x33 with ENABLE=0x0A lit the front flash LED (user visual, crcfix93 userspace). Driver dual-channel support lands in crcfix95 (pending boot verify). |
| 0x07 | BOOST_CFG | 0x09 | MIXED | **CONFIRMED default 0x09** on KL4 and **CONFIRMED init value**: driver probe writes 0x09, register reads back 0x09 after all crcfix94 tests, and torch+flash both operate correctly with it. Bit layout PROBABLE only (family datasheet): bit7 soft-reset class bit, bit3 LED-short fault detect enable, bit2 boost pass-mode, bit1 2/4 MHz select, remaining bits boost current limit — exact mapping UNKNOWN, do not write beyond vendor 0x09 without an experiment. |
| 0x08 | TIMING_CFG | 0x1A | CONFIRMED (table) | Low nibble = flash timeout code, high nibble preserved by driver (ramp function UNKNOWN). **Measured code table** (crcfix94, strobe auto-clear polled via ENABLE; measured includes ~3–20 ms poll overhead): codes 0–9 = (code+1)·40 ms (40,80,120,…,400 ms; measured 43/89/134/214/377/416 ms at codes 0/1/2/4/8/9); codes 10–15 = 600/800/1000/1200/1400/1600 ms nominal (measured 620/832/1062/1247/1453/1656 ms, within ~±5% + poll overhead). The linear 40 ms assumption fails above code 9 — driver now caps at 1600 ms and documents the jump. Vendor init writes 0x1F (code 15). |
| 0x09 | TEMP | 0x08 | UNKNOWN | NTC/threshold config (torch-polarity vs TEMP function select, threshold voltage, fault enables per datasheet snippet). Bits not isolated. |
| 0x0A | FLAG1 | 0x00 | MIXED | Fault flags. **Bit0 timeout CONFIRMED**: FLAG1 read 0x01 immediately after the crcfix94 timeout-terminated strobe, and 0x00 on later reads (read appears to clear the latch; also releases UVLO per datasheet). Bit2 thermal shutdown, bit5 LED1 short remain PROBABLE (OCP81373-family vendor assignments, never triggered on KL4; torch tests read 0x00 throughout). |
| 0x0B | FLAG2 | 0x00 | UNKNOWN | No bits identified. |
| 0x0C | DEVICE_ID | 0x3A | **CONFIRMED** | Read 0x3A repeatedly on KL4 at 0x63. Matches OCP81373 DEVICE_ID in MediaTek drivers; 81375 shares the family ID on this unit. |
| 0x0D | LAST_FLASH | 0x00 | UNKNOWN | Last-flash status register (family name). **Remained 0x00 after multiple KL4 flashes** (torch sweep + strobe, post-test dump 2026-12-11) — does not latch last code/current visibly; semantics still UNKNOWN. |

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
- KL4 driver policy (leds-ocp81375.c): crcfix94 was LED1-only;
  crcfix95 registers both channels (LED1 rear, LED2 front) with
  independent torch/flash control over the shared mode bits.
  DT caps each channel at 250 mA torch / 1 A flash, timeout
  ≤ 1600 ms (measured code table above).

## crcfix94 verification log (2026-12-11, driver `leds-ocp81375`)

- Probe: DEVICE_ID 0x3A accepted, init sequence ran (ENABLE→0,
  BOOST_CFG=0x09, TIMING_CFG=0x1F, FLAG1 read), `white:flash`
  registered (max_brightness 64 from DT 250 mA cap).
- Torch sweep 1→8→16→32→48→64: user-visible monotonic ramp;
  TORCH_LED1 readbacks 0x80/0x87/0x8F/0x9F/0xAF/0xBF; ENABLE 0x89
  while on, 0x80 at brightness 0. Post-sweep reg05 retained 0xBF
  (brightness 0 only clears ENABLE).
- Strobe 500 mA / ~520 ms: user-visible bright flash; during:
  ENABLE=0x8D, FLASH_LED1=0x9F (code 31); after timeout with no
  intervening write: ENABLE=0x81 (mode bits auto-cleared),
  FLAG1=0x01 (timeout bit), later reads FLAG1=0x00 (read clears
  latch — sysfs flash_fault also read empty after a direct read).
- Post-test register dump: 01=0x81 02=0x01 03=0x9F 04=0x00
  05=0xBF 06=0x00 07=0x09 08=0x1C 09=0x08 0x0A=0x00 0x0B=0x00
  0x0C=0x3A 0x0D=0x00. (04/06 = 0x00 are driver-written LED2-off
  values, not defaults.)

## crcfix95 pre-boot measurements (2026-12-11, crcfix94 boot)

- **LED2 = front flash (CONFIRMED)**: userspace torch on LED2 only
  (TORCH_LED2=0x33, ENABLE=0x0A) lit a light at the front of the
  phone (user visual). LED1 = rear flash (sweep/strobe tests).
- **Timeout table measured** by polling ENABLE mode-bit auto-clear
  during strobes at 500 mA flash current (see TIMING_CFG row):
  codes 0–9 linear 40 ms steps; codes 10–15 in 200 ms steps to
  1600 ms. A linear-(code+1)·40 ms assumption (old driver cap
  640 ms) is wrong above code 9.
- LAST_FLASH (0x0D) remained 0x00 after all timing strobes.
- FLAG1=0x01 (timeout bit) after every timeout-terminated strobe;
  FLAG2 remained 0x00 throughout.

## Method / provenance

Identified via: vendor DTBO decompile (fragment@12, dtbo_10),
vendor_boot string comparison (OCP81375 driver present, AW36515
absent), public OCP81375 rev1.3 datasheet + MediaTek
OCP81373/OCP81375 vendor drivers (register names, init sequence,
ENABLE values), then userspace i2cget/i2cset register scans and a
bounded torch experiment on crcfix93 with user visual confirmation.
Update this file as experiments resolve UNKNOWN fields; move items
to CONFIRMED only with a recorded experiment (date + method).
