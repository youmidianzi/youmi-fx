# Alienware 16 Area-51 (AA16250) AlienFX LED Mapping

Hardware-verified 133-LED lighting mapping for the **Alienware 16 Area-51 (AA16250)**, compatible with [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools).

**Alienware 16 Area-51 (AA16250)** 实测验证的 133 颗灯光映射参数包，兼容开源项目 [T-Troll/alienfx-tools](https://github.com/T-Troll/alienfx-tools)。

---

## Hardware Identifiers / 硬件标识

| Device Index | Device Name | VID:PID (Hex) | VID / PID (Dec) | Protocol | LED Count |
| :--- | :--- | :--- | :--- | :--- | ---: |
| Device #0 | Alienware AW-ELC (Chassis) | `187C:0551` | `6268 / 1361` | APIv4 | 41 |
| Device #1 | DELL Technologies Keyboard | `0D62:2BBC` | `3426 / 11196` | APIv5 | 92 |
| **Total** | | | | | **133** |

### Chassis Zones (Device #0 — AW-ELC, 41 LEDs)
- **Rear Thermal Shelf (`rear_bar`)**: Light IDs `0..26` (27 LEDs)
- **Power Button (`power`)**: Light ID `27` (1 LED)
- **Alienhead Logo (`head`)**: Light ID `28` (1 LED)
- **Fans (`fans`)**: Light IDs `29, 30` (2 LEDs)
- **Touchpad (`touchpad`)**: Light IDs `31..40` (10 LEDs)

### Keyboard (Device #1 — Cherry Mechanical Per-Key RGB, 92 LEDs)
- Full per-key RGB control across 92 light IDs (including 3-LED spacebar `105, 107, 110`, media keys `16, 17, 18, 19`, arrows `114, 133, 134, 135`).

---

## Field Notes / 实测要点

1. **Clear AWCC global effect before per-key control (APIv5)**:
   On the `0D62:2BBC` keyboard, send `setglobal=1,0,1` once before `setone=1,<id>,<r>,<g>,<b>` commands; otherwise the active AWCC global lighting theme may override individual key colors.
2. **Batching `setone` commands**:
   Passing multiple `setone=...` arguments in a single `alienrgb-cli.exe` invocation significantly reduces USB overhead and avoids visible row-by-row tearing.
3. **Comparison with 18-inch AA18250**:
   The 18-inch AA18250 uses a different keyboard PID (`0D62:6ABC`, 103 keys with numpad) and a 44-LED AW-ELC layout (`0..30` rear bar, `32` logo, `33..34` fans, `35..44` touchpad). Do not mix the two chassis zone tables.

---

## Files Included / 文件说明

- `AA16250_devices_snippet.csv` — Drop-in snippet formatted for `alienfx-tools` (`Mappings/devices.csv`).
- `AA16250_mapping.csv` — Complete 133-LED flat CSV reference table with zone labels.
- `aa16250_zones.json` — Structured JSON containing `device_match`, `zones`, and `key_groups`.
- `LICENSE` — MIT License.

## Usage with `alienfx-tools` / 使用方法

1. Open `Mappings/devices.csv` in your `alienfx-tools` directory.
2. Append the contents of `AA16250_devices_snippet.csv` to `devices.csv` (or import via `alienrgb-gui`).
3. Test via `alienrgb-cli.exe`:
   ```bat
   alienrgb-cli.exe status
   alienrgb-cli.exe setglobal=1,0,1 setone=1,43,0,220,255 setone=0,28,0,220,255
   ```

---

## Credits / 致谢

Measured and published by **有米电子 (youmidianzi.com)** — GitHub [`@youmidianzi`](https://github.com/youmidianzi).
Released under the MIT License.
