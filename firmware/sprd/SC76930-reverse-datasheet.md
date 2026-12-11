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
| 0x00 | Input current limit [4:0] (+100 mA, 100 mA steps) | PROBABLE | Code 4 (0x04) → supplement discharge (input capped ~500 mA, SDP-like). Android state 0x2B (code 11 = 1.2 A). Bits[7:5] unknown (001 in Android state, preserved by driver writes). |
| 0x01 | Charger control 0 | MIXED | **Bit3 = charge enable (CONFIRMED)**: clear → charging stops, battery supplements load (−151 mA FGU); set → charging resumes. Bit6: clear → still charges (WD_RST-like transient, PROBABLE). Other bits unknown. (BQ25601 has CHG_CONFIG at bit4 — SC76930 differs.) |
| 0x02 | Charge current limit [5:0] (60 mA steps) | CONFIRMED (field), PROBABLE (step) | Write 0x00 → charging stops (battery supplement −260 mA); restore 0x88 → charging resumes. Android left 0x88 (code 8). Bits[7:6]=10 in Android state — function unknown (step-select? boost limit?). Step size assumed 60 mA from BQ25601 family. Calibration attempt 2026-12-11 inconclusive: sysfs 120000 µA→reg 0x82 (code 2), 240000→0x84 (code 4), 2040000→0xA2 (code 34) confirms driver code arithmetic (µA/60000), but FGU averages showed no plateau (−111 mA / −166 mA at the 120/240 mA settings, +253 mA restored at 2.04 A) because the PC-USB input is the bottleneck — absolute step remains PROBABLE. |
| 0x03 | Pre-charge [7:4] / termination [3:0] (60+60n mA) | PROBABLE | Android 0x20 (iprechg 180 mA, iterm 60 mA). Driver writes accepted. |
| 0x04 | Charge voltage limit [7:3] (3856+32n mV) | PROBABLE | Android 0x80 (code 16 = 4368 mV). Driver-programmed 4400 mV (0x88) accepted, termination behaviour at full not yet observed. |
| 0x05 | Charger control 1 (EN_TERM[7], watchdog[5:4], timers) | MIXED | Android 0x90 (WD=40 s). Driver disables watchdog (→0x80) without ill effect observed. **Bit4 = charging active (CONFIRMED 2026-12-11)**: plugged+charging 0x90, plugged+inhibited-charge 0x80, unplugged 0x00. Bit7 set whenever input present (both plugged states), clear unplugged — but driver also writes bit7 as config, so its status-vs-config role is ambiguous. |
| 0x06 | Charger control 2 (VINDPM[3:0]? OVP/BOOSTV?) | UNKNOWN | Android 0x00. Driver writes code 6 (BQ25601 4.5 V formula): 5 V input still accepted (charging verified on PC USB). Dedicated VINDPM-threshold experiments inconclusive (FGU counter resets confound slopes); encoding unresolved but code 0 and code 6 both accept 5 V. Observed 2026-12-11: bit4 = 1 unplugged, 0 plugged (auto and inhibited) — inverse input correlation, semantics unknown. |
| 0x07 | Charger control 3 (BATFET_DIS? VINDPM bank?) | UNKNOWN | Android 0x06. Bit meanings unidentified. |
| 0x08 | Not status (function UNKNOWN) | CONFIRMED (static) | **Static 0x52 in all states including unplugged/discharging** (re-verified 2026-12-11): BQ-style VBUS/charge/PG decoding of this register is meaningless on SC76930 and made psy STATUS/ONLINE permanently wrong (always "Charging", online=0). Function of the static value unidentified (config/ID class). Driver no longer uses REG08 for SC76930 status (crcfix96). |
| 0x09 | Fault status + input present | MIXED | **Bit6 = input present (CONFIRMED 2026-12-11)**: 0x40 plugged (charging and inhibited alike), 0x00 unplugged. In the BQ25601 layout bit6 is unparsed/reserved (WDT=bit7, CHRG faults[5:4], BAT fault=bit3, NTC=[2:0] — those fault fields remain PROBABLE). Driver now derives ONLINE from REG09 bit6 for SC76930. |
| 0x0A | Status 1 | UNKNOWN | 0x04 static. |
| 0x0B | Part information (?) | UNKNOWN | Reads 0x00 always. Not a TI-style part ID. |
| 0x0C–0x0F | Unknown (2d 05 04 a1 in Android state) | UNKNOWN | Static across all states tested (plugged PC/wall, unplugged, driver writes). Candidates: ADC readings, trim, or ID — unproven. |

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
- REG02 absolute 60 mA step: calibration attempt inconclusive
  (input-limited regime, see REG02 row). Needs PD/wall source.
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
