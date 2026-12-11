# SC76930 reverse-engineered register datasheet (KL4 / TECNO POP 9)

Empirically derived from the chip on i2c6 @0x6a (Southchip SC76930,
single-cell NVDC buck charger w/ OTG boost). No public datasheet was
available; everything here was identified on real hardware in the
KL4 bring-up (Dec 2026). Fields are graded:

- **CONFIRMED** — direct experiment (write → observe FGU/chip response)
- **PROBABLE** — consistent with BQ25601-layout experiments + values,
  not yet isolated by a dedicated experiment
- **UNKNOWN** — observed values only, semantics unidentified

Register map is 16 bytes (0x00–0x0F); reads ≥0x10 return 0xFF.
Values below are the Android-programmed state observed at first dump
(chip retains config across reboots; it is NOT power-on defaults).

| Reg | Name (probable) | Conf. | Notes |
|-----|-----------------|-------|-------|
| 0x00 | Input current limit [4:0] (+100 mA, 100 mA steps) | PROBABLE | Code 4 (0x04) → supplement discharge (input capped ~500 mA, SDP-like). Android state 0x2B (code 11 = 1.2 A). Bits[7:5]=001 in all observed states (preserved by driver writes). Code arithmetic CONFIRMED 2026-12-11: sysfs ilim 100/200/300/400/500 mA → reg00 0x20/0x21/0x22/0x23/0x24 (code = mA/100 − 1, +100 mA offset). Absolute step: FGU sweep monotonic but plateaued at 400 mA (source/load confounds) — remains PROBABLE. |
| 0x01 | Charger control 0 | MIXED | **Bit3 = charge enable (CONFIRMED)**: clear → charging stops, battery supplements load (−151 mA FGU); set → charging resumes. Bit6: clear → still charges (WD_RST-like transient, PROBABLE). Other bits unknown. (BQ25601 has CHG_CONFIG at bit4 — SC76930 differs.) |
| 0x02 | Charge current limit [5:0] (60 mA steps) | CONFIRMED (field), PROBABLE (step) | Write 0x00 → charging stops (battery supplement −260 mA); restore 0x88 → charging resumes. Android left 0x88 (code 8). Bits[7:6]=10 in Android state — function unknown (step-select? boost limit?). Step size assumed 60 mA from BQ25601 family. Calibration attempts 2026-12-11 inconclusive: code arithmetic CONFIRMED (sysfs 120000 µA→reg 0x82 code 2, 240000→0x84 code 4, 360000→0x86 code 6, 2040000→0xA2 code 34 = µA/60000), but no FGU plateau at the setting — first attempt plug-confounded (−111/−166 mA), clean plugged-headless rerun gave +76.8/+181.2/+185.8 mA at 120/240/360 mA settings (input ceiling ~180–220 mA battery current under a 500 mA input limit masks plateaus ≥240 mA). Absolute step remains PROBABLE; needs a PD/wall source with headroom. |
| 0x03 | Pre-charge [7:4] / termination [3:0] (60+60n mA) | PROBABLE | Android 0x20 (iprechg 180 mA, iterm 60 mA). Driver writes accepted. |
| 0x04 | Charge voltage limit [7:3] (3856+32n mV) | CONFIRMED (formula) | Android 0x80 (code 16 = 4368 mV). **Write/readback arithmetic exact (2026-12-11)**: set 4200 mV → readback 4176 mV, reg 0x50 (code 10); set 4400 mV → 4400 mV, reg 0x88 (code 17); both fit 3856+32·code exactly. Termination behaviour at full still not observed (needs full charge). |
| 0x05 | Charger control 1 (EN_TERM[7], watchdog[5:4], timers) | MIXED | Android 0x90 (WD=40 s). Driver disables watchdog (→0x80) without ill effect observed. **Bit4 = charging active (CONFIRMED 2026-12-11)**: plugged+charging 0x90, plugged+inhibited-charge 0x80, unplugged 0x00. Bit7 set whenever input present (both plugged states), clear unplugged — but driver also writes bit7 as config, so its status-vs-config role is ambiguous. |
| 0x06 | Charger control 2 (VINDPM[3:0]? OVP/BOOSTV?) | UNKNOWN | Android 0x00. Driver writes code 6 (BQ25601 4.5 V formula): 5 V input still accepted (charging verified on PC USB). Dedicated VINDPM-threshold experiments inconclusive (FGU counter resets confound slopes); encoding unresolved but code 0 and code 6 both accept 5 V. Observed 2026-12-11: **bit4 = inverse input presence (CONFIRMED correlation)**: 1 unplugged, 0 plugged (auto and inhibited). **Driver caveat**: sysfs input_voltage_limit writes (4.5 V/5.0 V) never changed REG06 low bits (readback sysfs returned the set value, not a reg-derived one) — do not trust vindpm sysfs on SC76930 until its encoding is found; the field is not bits[3:0] as the BQ driver assumes. |
| 0x07 | Charger control 3 (BATFET_DIS? VINDPM bank?) | UNKNOWN | Android 0x06. Bit meanings unidentified. |
| 0x08 | Not status (function UNKNOWN) | CONFIRMED (static) | **Static 0x52 in all states including unplugged/discharging** (re-verified 2026-12-11): BQ-style VBUS/charge/PG decoding of this register is meaningless on SC76930 and made psy STATUS/ONLINE permanently wrong (always "Charging", online=0). Function unidentified; **writable** (write 0x00 sticks, restore 0x52 ok — tested 2026-12-11, no ill effect in <1 s window), so config/trim class rather than RO status/ID. Driver no longer uses REG08 for SC76930 status (crcfix96) and never writes it. |
| 0x09 | Fault status + input present | MIXED | **Bit6 = input present (CONFIRMED 2026-12-11)**: 0x40 plugged (charging and inhibited alike), 0x00 unplugged. In the BQ25601 layout bit6 is unparsed/reserved (WDT=bit7, CHRG faults[5:4], BAT fault=bit3, NTC=[2:0] — those fault fields remain PROBABLE). Driver now derives ONLINE from REG09 bit6 for SC76930. |
| 0x0A | Status 1 (?) | UNKNOWN | 0x04 in all states tested; **writable** (write 0 sticks, restore ok, 2026-12-11). Semantics unknown. |
| 0x0B | Unknown (part-info-like) | UNKNOWN | Reads 0x00 in normal operation. **Writable mask 0x61** (tested 2026-12-11): write 0xFF → reads 0x61 (bits 6,5,0 writable; other bits RO 0), write 0x00 → 0x00. Not a TI-style RO part ID on this clone. Function of bits 6/5/0 unknown; driver never writes REG0B. |
| 0x0C–0x0D | Unknown (0x2D, 0x05) | UNKNOWN | Static across all states tested. **Writable** (write 0 sticks, restore ok, 2026-12-11) — trim/config class. |
| 0x0E–0x0F | Unknown (0x04, 0xA1) | UNKNOWN | Static across all states tested. **Read-only** (write 0x00 ignored, values persist — tested 2026-12-11): factory trim/ID class. |

## Behaviour notes

- Autonomous mode: the chip charges from Android-programmed registers
  with no driver present (verified: +277 mA FGU charging on PC USB in
  a kernel with no charger driver bound).
- Charge-enable GPIO: ap_gpio 62 (`charge,chg-enable-gpio` in vendor
  DTBO). **CONFIRMED active-low** (2026-12-11): driving HIGH disables
  all charging (battery supplements indefinitely); driving LOW (or
  leaving LK state) enables charging. Driver must assert low.
- Watchdog: REG05 bits[5:4]; Android state = 40 s. Our driver disables
  it (no ill effect observed; chip keeps charging).
- NVDC supplement: with ichg=0 or charge disabled, system runs from
  adapter and battery supplements peaks (FGU ≈ −150..−260 mA at idle
  headless load on PC USB) — the basis for laptop-style conservation
  mode (see kernel charge_behaviour, journal 152/155).

## Completion status — what remains UNKNOWN and why

Attempted full completion 2026-12-11. The following could not be
resolved safely/instrumentably on the bench available (PC USB-A
source only, no variable supply, no current meter, battery at
32%): each names the missing experiment.

- REG00 bits[7:5] + absolute input-limit step: needs input-limit
  sweep under a source with headroom above load+charge (PD/wall).
- REG01 bits other than bit3 (incl. bit6 watchdog-reset role):
  needs a watchdog-expiry experiment (program WD timer, wait).
- REG02 absolute 60 mA step: two calibration attempts
  inconclusive (plug-confounded, then input-ceiling-masked —
  see REG02 row). Needs PD/wall source with >1 A headroom.
- REG03 pre-charge/termination currents: needs deep-discharge
  then charge-from-empty observation.
- REG04 charge-voltage calibration + termination-at-full
  behaviour: needs a full charge to CV taper (hours).
- REG05 watchdog field + bit7 config-vs-status duality: needs
  watchdog-expiry experiment (bit4 charging-active is CONFIRMED).
- REG06 VINDPM encoding + bit4 inverse-input bit: needs a
  variable-VIN sweep (bench supply / PD with programmable PDO).
- REG07 (BATFET-dis class bits could cut system power): left
  untouched deliberately; needs a real datasheet or a
  recovery-planned bit test.
- REG08 function (static 0x52): no consumer found; may be
  config/ID. REG08 is CONFIRMED not-status (see table).
- REG09 fault bits beyond bit6 (CONFIRMED input-present): needs
  fault injection (NTC disconnect, thermal) — not attempted.
- REG0A (0x04), REG0B (0x00), REG0C–0F (2d 05 04 a1): static
  across plugged/unplugged/inhibited/charging states tested
  2026-12-11; trim/ID class, no consumer found.

## Method / provenance

Identified via: register dumps (i2cget), single-field write
experiments with sc27xx-fgu current_now / charge_now slope as ground
truth, and cross-checks against BQ25601/SGM41516/Southchip-family
datasheets (layouts similar, bit positions not always identical).
Update this file as experiments resolve UNKNOWN fields; move items
to CONFIRMED only with a recorded experiment (date + method).
