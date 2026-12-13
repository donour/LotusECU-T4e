# Emira 8900689277A — Torque Management Analysis

Units: torque in Nm, 911 (0x38F) = "no request / no limit". Names below are the Ghidra labels in
`emira_8900689277A.bdc` (scripts `ghidra_scripts/ApplyEmiraTorque.java`, `ApplyEmiraFriction.java`,
`ApplyEmiraTorqueLimit.java`, `ApplyEmiraMisfire.java`).

> **Correction (2026-12-07):** an earlier version of this file described `torque_limiter()` and the
> cal tables at 0x4F4C–0x568C as torque-limit arbitration. That was wrong: it is the **OBD misfire
> monitor** (see the last section). The real torque limiting is the request arbitration inside
> `torque_to_load_target_inner`.

---

## 1. Torque model (`torque_to_load_target_inner`)

```
torque_mbt        = tbl_torque_mbt(rpm, air_charge_mg)            0x47A0 (16x16 u16, axes 0x4760/0x4780)
torque_actual     = torque_mbt * firing_cyls/6
                    * tbl_spark_torque_eff(rpm, spark delta)/255  0x3626 (axes 0x3606/0x3616)
                    * tbl_torque_lambda_eff(cmd lambda)           0x0BDE (Q15)
torque_loss_total = -( tbl_torque_friction_pumping(rpm, load)     0x1F3E (20x20 u8, axes 0x1F16/0x1F2A)  base
                     + tbl_torque_friction_ect(ECT, load)         0x35C6 (8x8, axes 0x35B6/0x35BE)       cold
                     + tbl_torque_accessory(charge_load_cmd/40)   0x0AFE (axis 0x0AEE)                   accessory
                       * tbl_torque_accessory_weight(rpm)/255 )   0x168A (axis 0x1682)
torque_net        = torque_actual + torque_loss_total, clamped -112..911
```

- `firing_cyls` = 6 − `cyl_disabled_count` (cylinders cut by `cyl_disable_mask` or a misfire bank cut).
- `tbl_torque_spark_min_frac` 0x34B6 (axes 0x3496/0x34A6) chooses spark-only vs cylinder-cut reduction.
- `charge_load_cmd` comes from `charge_control` (0xA2EBA8, probably the alternator). It ramps
  between 2000 and `tbl_charge_load_ceiling(rpm)`×40 (0x59AE, axis 0x59A6).
- `torque_driver_demand` (0x40003668) = min(driver request, torque potential at the
  throttle-predicted load).

Torque → load target: `0x3036` (16×16 u16, axes 0x2FF6 rpm / 0x3016 torque) converts the final
target torque to a load target. The rate-limit constants listed in the old version of this file
(0x222, 0x32C–0x336) have not been re-verified, so they are omitted here.

---

## 2. Torque limiting / intervention arbitration

All requests are min-arbitrated into `torque_target_air` (0x40001E80, slow/throttle path) and
`torque_target_spark` (0x40001E5C, fast/spark path). `torque_intervention_src` (0x40003662) records
the winner: 1 TCS, 2 MSR, 4 TCU, 8 internal, 0x10 IPS shift.

| Source | Producer | Signals | Notes |
|---|---|---|---|
| ESP traction control | `can_rx_esp_unpack` (0xA05984) | `esp_tcs_req_air` / `_spark` = raw − 500 Nm (valid < 0x800), `esp_tcs_active` | held `CAL_torque_req_hold_ticks` (0x50) |
| ESP MSR (drag-torque increase) | same | `esp_msr_req`, `esp_msr_active` | only above driver demand, capped at 100 Nm |
| TCU (auto only) | `can_rx_tcu_unpack` (0xA0613C) | `tcu_torque_req` = raw/4 + 400 Nm | |
| IPS shift (auto only) | `ips_shift_torque_ctrl` (0xA3C2F4) | `ips_shift_torque_req_air` / `_spark` | overrides when `ips_shift_torque_active` |
| Torque inhibit | `torque_inhibit_limit_update` (0xAB036C) | `torque_inhibit_limit` | `can158_state` (CAN B 0x158) = 10/12 or `can180_trq_req` (CAN A 0x180) = 2 → ramp to `CAL_torque_inhibit_limit_nm` (0xEC50 = 0, i.e. cut); `can180_trq_req` = 1 → hold at driver demand/2 |
| Brake-stall limiter (auto only) | `stall_torque_limit_update` (0xAAFCE8) | `stall_torque_limit` | see below |

Internal limit: `torque_limit_internal` = min(`torque_arb_stall`, `torque_arb_inhibit`). The stall
limit releases at `CAL_stall_limit_release_step` (0x2D8) Nm/tick.

Anti-stall floor: if `torque_limit_internal` > `CAL_torque_inhibit_limit_nm` and rpm <
`CAL_torque_floor_rpm` (0xF8 = 970; `CAL_torque_floor_rpm_hyst` 0x1B2 = 1100 once active), both
targets are raised to `CAL_torque_floor_nm` (0xF2 = 40 Nm).

### Brake-stall limiter (IPS)

State machine `stall_state` 0..5. It arms when `stall_inhibit_flags` & 0x1FFF == 0
(`stall_inhibit_flags_calc`). The conditions are: ECT between `ect_cold_thr` (0x43DF) and `ect_hot_thr`
(0x43DE) (the shared cluster ECT warning thresholds), pedal > `stall_pedal_enable` (0xF0AE = 71.6 %), brake held, TCU in drive, stationary, IPS.

While armed the limit starts at `stall_torque_base` (0x288 = 70) × 256 / `tcu_ratio_raw`, ramps by
`stall_ramp_step` (0x85EB = 15 Nm/tick) up to `stall_torque_max` (0x85F6 = 210 Nm), and releases
once the car moves. Its timers and status cals are at 0x85E4–0x8609 and 0xEC34.

The owner states the V6 has no launch control, so this is read as torque-converter stall
protection. It may instead be vestigial launch logic from the shared platform.

---

### CAN frames that limit or inhibit torque

RX messages come from two slot tables, bus A at 0xAC7750 (49 msgs) and bus B at 0xAC7D00 (33 msgs,
including OBD 0x7DF/0x7E0). The unpack routines are named `canA_rx_<id>_unpack` / `canB_rx_<id>_unpack`
(`ApplyEmiraCanRx.java`). Each signal has a status byte: 1 = OK, 2 = E2E/counter error, 3 = timeout.
Every torque-related signal falls back to "no request" on error.

| Frame | Signal | Bits | Effect |
|---|---|---|---|
| B 0x124 (E2E id 0x07E6, CRC byte 4) | `esp_trq_tcs_flag` | byte2 b7 | selects TCS mode |
| | `esp_trq_msr_flag` | byte0 b3 | selects MSR (drag-torque increase) mode |
| | `esp_trq_req1_raw` | byte0 b0-2 : byte1 | raw − 500 Nm; TCS air-path request, or MSR request |
| | `esp_trq_req2_raw` | byte2 b0-2 : byte3 | raw − 500 Nm; TCS spark-path request |
| B 0x158 (E2E id 0x84, CRC byte 0) | `can158_state` | byte1 b4-7 | 10 or 12 → torque cut to 0 Nm; 9 required to arm the brake-stall limiter; 3/6/10/12 inhibit a further feature. Probably gear-selector position (unconfirmed) |
| A 0x180 | `can180_trq_req` | byte0 b2-3 (valid byte7 b5) | 2 → torque cut to 0 Nm, 1 → hold at driver demand/2; sender unknown |
| TCU frame (not located) | `0x4001C0D8` / valid `0x4001C0DA` | — | `tcu_torque_req` = raw/4 + 400 Nm. The writer of this signal block was not found in the RX tables. |

## 3. Misfire monitor (formerly mislabelled `torque_limiter`)

`misfire_monitor_task` (0xA6FE6C), `misfire_detect_cyl_events` (0xA70BE8),
`misfire_cyl_dtc_eval` (0xA6F7A4), `misfire_cat_protect_cyl_cut` (0xA6F6D8).

- The crank ISR stores the 120° segment time per cylinder (`misfire_seg_time_store`). Roughness =
  crank acceleration minus the learned per-cylinder/per-rpm correction. It is counted against the
  thresholds below.
- 200-rev window (600 firings): the bank rate is compared against `tbl_misfire_cat_rate_thr`×2. A
  failure sets **P1302** and cuts fuel to cylinders with more than 60 % of that bank's misfires.
- 1000-rev window: the rate is compared against `misfire_emission_thr` (0x4484 = 24). A failure
  sets **P1301**.
- **P0301–P0306** when a cylinder has more than 10 % share in a failed window; **P0300** when 2 or
  more cylinders fail.

| Cal (manual / IPS) | Old (wrong) description | Actual |
|---|---|---|
| 0x53FC / 0x568C 16×16 u16 (axes rpm × air charge) | torque limit factor | `tbl_misfire_rough_thr` (offset-binary) |
| 0x5158 / 0x51F8 8×8 u16 | torque max by rpm | `tbl_misfire_dead_cyl_thr` (100 firings above = dead cylinder) |
| 0x4F5E / 0x4F98 4×5 u16 | torque limit by coolant | `tbl_misfire_thr_start_comp` (ECT at start × run time; first 2 s disabled) |
| 0x560C 8×8 u8 | torque → spark retard | `tbl_misfire_cat_rate_thr` |
| 0x5390 8 u8 | temp compensation | `tbl_misfire_min_torque` (monitor off below this torque_net) |
| 0x43DC/DD, 0x43E2/E3 | rpm / throttle windows | ECT window, engine_speed_axis window |
| 0x437E–0x4380, 0x43F8/FA, 0x443A, 0x4400, 0x4570 | monitor thresholds / reduction amounts | load-transient, rough-road (CAN wheel speed) holds |
| 0x4B99–0x4B9F, 0x4BA6/A7, 0x4DA6/A7 | monitor enables / debounce | DTC config P0300–P0306, P1301/P1302, debounce |

---

## Evora comparison

The earlier Evora mapping (Emira 0x5xxx tables ↔ Evora `CAL_torque_limit_*`) rested on the
misidentification and is withdrawn. The 911 Nm "no limit" sentinel is shared with the Evora
(C132E0278).
