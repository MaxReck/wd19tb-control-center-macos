# Architecture & Hardware Protocol Reference

This document records the hardware interfaces, macOS IOKit paths, and IPC contracts used by **Dell WD19TB Control Center**. For the complete reverse-engineering story, PIC32MX EC firmware disassembly details, ruled-out dead ends, and macOS 27 / Apple Silicon pitfalls we solved, see [REVERSE_ENGINEERING.md](REVERSE_ENGINEERING.md).

---

## 1. Dock Power Button & TI TPS65988 PD Telemetry (`AppleHPMIECS`)

The Dell WD19TB uses dual TI `TPS65988` USB-C PD controllers exposed to macOS over Thunderbolt IECS under `AppleHPMIECS` (`Route String = 1`):

- **`Address = 1`** — Upstream host cable port connected to the MacBook Pro (`90W` max PD contract on non-Dell hosts)
- **`Address = 0`** — Downstream rear Thunderbolt 3 / USB-C port (`15W` PD + DisplayPort Alt-Mode tunnel)

### UserClient Access (Read-Only)
`AppleHPMUserClient::initWithTask` allows opening `AppleHPMIECS` via:

```c
IOServiceOpen(svc, mach_task_self(), 0x2a, &conn);
```

when the caller runs as `root` (or holds `com.apple.USBCEntitlement`). Register reads invoke selector `0` (`HPM_SEL_IECS_READ`) via `IOConnectCallScalarMethod`:

```c
uint64_t in[5] = { chip_addr, reg, max_len, (uint64_t)vm_buf, 0ULL };
```

The daemon **never** calls any write selector, **never** opens internal Mac `AppleHPMIECS` nodes (`Route String == 0` or absent), closes all `AppleHPMUserClient` handles synchronously on `kIOMessageSystemWillSleep` (before `IOAllowPowerChange`) and on `kIOMessageServiceIsTerminated`/`kIOMessageServiceIsSuspended`, and skips DarkWakes until a full video wake + 5-second Thunderbolt settle period.

### Registers Read by `wd19tb-powerbutton`

| Register | Name | Usage |
| --- | --- | --- |
| `0x1a` | `Status` | Plug present, connection state, CC1/CC2 orientation, power/data role, VBUS status |
| `0x2f` | `Version` | ASCII chip & firmware identifier (e.g. `TPS65988 HW0030 FWF807.12.00 ZAce1`) |
| `0x32` | `TX Source Caps` | Advertised fixed PDO list (`5V/3A`, `9V/3A`, `15V/3A`, `20V/4.5A`) |
| `0x34` | `Active Contract PDO` | Currently negotiated voltage, current, and wattage |
| `0x3f` | `Power Status` | Raw port power status flags |
| `0x58` | `DP Status` | DisplayPort Alt-Mode configuration and HPD state |
| `0x75` | `TX Alert` | **Power button state** (`0x80000002` pressed, `0x80000003` released) — polled every 50 ms on the host port (`Addr=1`) only; other registers refresh every 5 s when a GUI client is connected |
| `0x77` | `Dock Identity` | Dell VID `0x413c` (`3c 41`), WD19TB PID `0xb070` (`70 b0`), ASCII `91DW`, max wattage |

---

## 2. Dell WD19TB Embedded Controller (`0x413c:0xb06e`, I2C `0xEC`)

`DockECService` reads the dock's PIC32MX Embedded Controller unprivileged over the Realtek RTS5487 USB HID-to-I2C bridge (`VID 0x413c`, `PID 0xb06e`) using standard 192-byte `IOHIDDeviceSetReport` / `IOHIDDeviceGetReport` transactions (matching `fwupd`'s `dell-dock` read protocol).

### Read-Only Commands Used

| Command | Payload | Purpose |
| --- | --- | --- |
| Hub `0xC0 / 0x09` | 12 bytes | USB 3.1 Gen2 hub firmware version (`resp[10..11]`) |
| EC `0x02` (`GET_DOCK_INFO`) | 1 + 183 bytes | Complete list of all 10 internal dock chip firmware versions (EC, Base PDs, Module PDs, USB Gen2/Gen1 hubs, Synaptics MST, Titan Ridge TBT) |
| EC `0x03` (`GET_DOCK_DATA`) | 1 + 103 bytes | Marketing name, Service Tag, PSU brick wattage (e.g. `180W`), module type, Board ID, `port0`/`port1` status bitmasks, package version |
| EC `0x05` (`GET_DOCK_TYPE`) | 1 + 1 byte | Dock family (`0x04` = Salomon / WD19) |
| EC `0x0f` (`GET_FW_UPDATE_STATUS`) | 1 + 1 byte | Firmware staging/update state (`0x01` = idle/complete) |

Disassembly of EC firmware `01.01.00.16` confirmed that EC read commands are strictly limited to `0x02`, `0x03`, `0x04`, `0x05`, and `0x0f`. No fan RPM, temperature sensor, or LED brightness commands exist on the EC I2C slave interface.

---

## 3. Real-Time Power Sensors (`AppleSMC` & `AppleSmartBattery`)

`AppleSmartBattery`'s `PowerTelemetryData` refreshes in IORegistry roughly once per minute. To provide true sub-second live wattage updates without root privileges, `CDDCBridge` (`wd_smc_read_power`) opens `AppleSMC` (`IOServiceOpen(..., 0)`) and reads standard floating-point (`flt `) SMC keys:

| SMC Key | Description | Units |
| --- | --- | --- |
| `PDTR` | DC-In total power from dock into MacBook Pro | Watts |
| `VD0R` | DC-In voltage from dock | Volts |
| `ID0R` | DC-In current from dock | Amps |
| `PSTR` | Mac system total power load | Watts |
| `PPBR` | Battery power | Watts |

`HostTelemetryService` pairs these with `AppleSmartBattery` (`AdapterDetails`, `CurrentCapacity`, `IsCharging`, `PowerOutDetails`) and macOS `IOUSBHostDevice` (`UsbPowerSinkAllocation`) under `AppleUSBXHCITR`.

---

## 4. Apple Silicon DDC/CI (`DCPAVServiceProxy` / `IOAVService`)

`DDCDisplayService` matches external `CGDirectDisplayID` monitors to their `DCPAVServiceProxy` (`Location == "External"`) by walking the IORegistry parent (`dispextN`) to its sibling `IOMobileFramebufferShim` (`DisplayAttributes.ProductAttributes.ProductID` / `ProductName`).

- **Symbols dynamically resolved from `IOKit.framework`:** `IOAVServiceCreateWithService`, `IOAVServiceWriteI2C`, `IOAVServiceReadI2C`.
- **Get VCP (`0x10` Brightness, `0x12` Contrast, `0x60` Input):** Writes `[0x82, 0x01, vcp, checksum]` to chip `0x37`, data address `0x51`, then polls `IOAVServiceReadI2C(av, 0x37, 0x00, reply, 12)` up to 5× (50 ms apart) validating the MCCS header (`0x6E 0x88 0x02 0x00 <vcp>`) and XOR checksum (`0x50 ^ reply[0..9] == reply[10]`).
- **Set VCP (`0x10`, `0x12`, `0x60`, `0xD6`):** Writes `[0x84, 0x03, vcp, hi, lo, checksum]` to chip `0x37`, data address `0x51`.

---

## 5. Daemon ↔ GUI IPC Protocol (`/var/run/wd19tb-powerbutton.sock`)

Newline-delimited JSON (NDJSON) over an `AF_UNIX` `SOCK_STREAM` socket (mode `0666`, max 8 concurrent clients, non-blocking `poll()` integrated into the daemon's 50 ms tick with a non-blocking self-pipe wakeup):

### Daemon → Client Events
- `{"type":"snapshot", ...}` — Full daemon state (PID, uptime, dock connected, button pressed, test mode, caffeine active, displays awake, decoded TPS65988 `ports[]`, last 64 `recent_events[]`).
- `{"type":"button","event":"down"|"up","held_ms":142,"reg75":"0x80000002","ts":...}` — Sub-20 ms press/release push events.
- `{"type":"gesture","gesture":"short_awake"|"short_asleep"|"double"|"long","action":"...","held_ms":142,"test_mode":false,"ts":...}`
- `{"type":"dock","event":"connected"|"disconnected","ts":...}`

### Client → Daemon Commands (Strictly Allowlisted)
- `{"cmd":"snapshot"}` — Request immediate full telemetry snapshot.
- `{"cmd":"reload"}` — Force immediate reload of `config.json`.
- `{"cmd":"set_test_mode","enabled":true|false}` — Suppress power actions while testing presses (auto-clears on client disconnect).
- `{"cmd":"set_caffeine","enabled":true|false}` — Toggle daemon `PreventUserIdleSystemSleep` assertion.
- `{"cmd":"trigger_action","action":"<built-in-action>"}` — Invoke an allowlisted built-in action (never accepts arbitrary shell commands over IPC).
