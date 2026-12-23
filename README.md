# Dell WD19TB Control Center for macOS

A native macOS **Control Center + Menu Bar utility** and lightweight read-only **LaunchDaemon** that makes the **Dell WD19TB / WD19TBS** Thunderbolt dock's physical power button work on macOS and exposes full live hardware telemetry, DDC/CI display controls, audio/Ethernet routing, safe undocking, and dock automations — with **System Integrity Protection (SIP) fully enabled** and **zero third-party dependencies**.

---

## Highlights

- **Working Physical Dock Power Button (Toggle Off & On):** Detects every press/release in ~20 ms directly from the dock's TI `TPS65988` USB-PD controller over Thunderbolt IECS (`AppleHPMIECS`).
- **Power Button Studio:** Live interactive button ring visualizer, **Live Test Mode**, configurable **Single Press (Awake / Asleep)**, optional **Double Press**, **Long Press** with hold-duration slider, debounce/cooldown control, and custom **macOS Shortcuts** or **shell commands**.
- **Real-Time Power & USB-C PD Telemetry:** Sub-second **AppleSMC** live power draw (`PDTR` / `VD0R` / `ID0R`) with Swift Charts sparkline, Dell AC brick wattage (`180W` / `130W`) from the dock EC, live USB bus power allocation (`UsbPowerSinkAllocation`), and a **TI TPS65988 Dual-Port Inspector** (host cable + rear Thunderbolt USB-C).
- **External Monitor Controls (DDC/CI):** Hardware **Brightness**, **Contrast**, **Input Source switching** (DisplayPort 1/2, HDMI 1/2, USB-C), and **Monitor Standby** via Apple Silicon `IOAVService`, plus automatic re-sync when displays wake.
- **Ports, Audio, Ethernet & Safe Undock:** Live Thunderbolt 3 (`40 Gb/s`) link info, hierarchical dock USB hub & peripheral tree, CoreAudio output/input routing + mute/volume, Gigabit Ethernet inspector (separating dock built-in LAN from downstream monitor/hub LAN) with live RX/TX throughput and DHCP renew, and one-click **Safe Undock** to eject all dock-mounted drives.
- **On-Dock Automations & 10-Chip Firmware Inventory:** Automatic audio switching, Keep-Awake (Caffeine), Wi-Fi auto-disable on active Ethernet, custom connect/disconnect hooks, Launch at Login, and a complete read-only readout of all **10 internal dock chip firmware versions** with an on-demand read-only **LVFS** update check.

---

## How It Works

On non-Dell laptops (including MacBooks), the WD19TB Embedded Controller (firmware ≥ `01.01.00.07`, *"Universal Power Button"*) does **not** send USB HID power keys or Dell Custom Mode VDM packets. Instead, it writes **USB-PD 3.1 Extended Alert Data Objects (ADOs)** into its host-port TI `TPS65988` PD controller **register `0x75` (`TX Alert`)**:

- `0x80000002` — physical power button **pressed**
- `0x80000003` — physical power button **released**

macOS exposes the dock's `TPS65988` over Thunderbolt IECS (`AppleHPMIECS`). Our root LaunchDaemon performs **100% read-only** polls of register `0x75` every 20 ms (<0.1% CPU) and streams live button events + decoded PD port telemetry over a local Unix domain socket (`/var/run/wd19tb-powerbutton.sock`) to the unprivileged SwiftUI Control Center app.

```mermaid
flowchart LR
    subgraph Hardware["Dell WD19TB Hardware (100% Read-Only EC & PD)"]
        EC["EC PIC32MX\nHID-I2C 0x413c:0xb06e"]
        PD["TI TPS65988 x2\nAppleHPMIECS Route 1"]
        MON["External Monitors\nDDC/CI (IOAVService)"]
        BUS["Thunderbolt 3 (40 Gb/s)\nUSB Hubs / LAN / Audio"]
    end

    subgraph Daemon["wd19tb-powerbutton v2 (Root LaunchDaemon)"]
        HPM["20 ms Read-Only Poller\n& Gesture FSM"]
        IPC["Unix Domain Socket\n/var/run/wd19tb-powerbutton.sock"]
        ACT["User Action Runner\n(drops to console UID)"]
    end

    subgraph App["WD19TB Control Center.app (SwiftUI, Unprivileged)"]
        UI["Menu Bar Popover &\n6-Tab Control Center"]
        SVC["EC / AppleSMC / DDC / CoreAudio /\nEthernet / DiskArb / Automations"]
    end

    PD -->|Read-only IECS| HPM
    HPM --> ACT
    HPM <-->|NDJSON| IPC <--> UI
    EC -->|Read-only HID-I2C| SVC
    MON <-->|DDC/CI| SVC
    BUS --> SVC
    SVC --> UI
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the register map, EC HID-I2C protocol, IPC NDJSON spec, and Apple Silicon DDC/CI packet details, and [docs/REVERSE_ENGINEERING.md](docs/REVERSE_ENGINEERING.md) for the full firmware disassembly notes, dead ends ruled out, and macOS 27 / Apple Silicon quirks solved during development.

---

## Requirements

- **macOS 15.0+** (tested on Apple Silicon M4 Pro, macOS 27.3.1, SIP enabled)
- **Xcode / Swift 6+** toolchain (`clang`, `swift`) for building from source
- **Dell WD19TB / WD19TBS** Thunderbolt dock (EC firmware ≥ `01.01.00.07`; tested with `01.01.00.16`)

---

## Installation

```bash
git clone https://github.com/MaxReck/wd19tb-control-center-macos.git
cd wd19tb-control-center-macos

# Build v2 daemon + release macOS .app bundle
make all

# Run C daemon unit tests + Swift unit tests
make test

# Install LaunchDaemon, shared config, and /Applications/WD19TB Control Center.app
sudo ./install.sh

# Launch the Control Center
open "/Applications/WD19TB Control Center.app"
```

### Uninstall

```bash
sudo ./uninstall.sh           # removes daemon, socket, and .app (preserves config.json)
sudo ./uninstall.sh --purge   # removes everything including config.json and logs
```

---

## Configuration

Settings are shared in `/Library/Application Support/WD19TBControlCenter/config.json` (owned by your user so the Control Center saves changes instantly without `sudo` prompts, and hot-reloaded by the daemon automatically).

### Supported Button Actions

| Action Token | Behavior |
| --- | --- |
| `lock_and_display_sleep` | Locks the active session (`SACLockScreenImmediate`) and puts displays to sleep (`pmset displaysleepnow`) |
| `wake_displays` | Wakes displays via `IOPMAssertionDeclareUserActivity` + `caffeinate -u` |
| `display_sleep` | Puts displays to sleep without explicitly locking |
| `lock_screen` | Locks screen immediately |
| `system_sleep` | Full macOS system sleep (`pmset sleepnow`) |
| `toggle_mute` | Toggles CoreAudio default output mute (as console user) |
| `toggle_caffeine` | Toggles a daemon-managed `PreventUserIdleSystemSleep` assertion |
| `shortcut` | Runs a named macOS Shortcut (`/usr/bin/shortcuts run <name>`) as console user |
| `shell_command` | Runs a `/bin/zsh -lc <cmd>` command strictly as console user |
| `none` | Disabled |

### CLI Modes (`wd19tb-powerbutton`)

The daemon can also be run standalone for debugging or headless use:

```bash
# Watch live button press/release events without taking power actions
sudo ./daemon/wd19tb-powerbutton --test

# Run with a custom config file or legacy preset
sudo ./daemon/wd19tb-powerbutton --config "/Library/Application Support/WD19TBControlCenter/config.json"
sudo ./daemon/wd19tb-powerbutton --action smart   # smart | sleep | lock | display
```

---

## Security & Hardware Safety Model

- **100% Read-Only Dock EC & PD Hardware:** Neither the daemon nor the app ever writes to dock EC registers or TI `TPS65988` PD registers.
- **Zero Root in the GUI:** `WD19TB Control Center.app` runs entirely as your standard unprivileged user account.
- **Strict Privilege Drop in Daemon:** Only `wd19tb-powerbutton` runs as a root LaunchDaemon (required by macOS's `AppleHPMUserClient` when SIP is enabled). Because `config.json` is user-writable, the daemon **never** runs user-configured commands, Shortcuts, CoreAudio mute, or screen lock as `root`—every user action drops privileges via `launchctl asuser <uid>` + verified `initgroups`/`setgid`/`setuid` (explicitly refusing `uid 0`).

---

## Known Hardware Limitations

1. **Wake from Deep System Sleep / Cold Power-Off:** Short-press **OFF ↔ ON** toggling works reliably during macOS display sleep. Waking from full deep system sleep (`pmset sleepnow`) or cold shutdown is not possible via the dock button on macOS because `AppleHPM` masks incoming USB-PD 3.1 `Alert` interrupts while the Mac CPU is powered down.
2. **Downstream Dock USB-C Charging Wattage:** Devices charging directly from the WD19TB's front or rear USB-C ports draw straight from the dock's `180W` AC brick without passing through the MacBook Pro's SMC, and Dell's EC firmware does not expose a wall-side wattmeter over I2C. **Mac Live Draw** reflects real-time `AppleSMC` power delivered to the Mac, **Rear TBT / USB-C** shows the negotiated `TPS65988` PD contract, and **Dock USB Bus** shows live macOS `UsbPowerSinkAllocation`.
3. **Fan RPM, Internal Dock Temps & LED Brightness:** Not exposed over I2C by Dell's WD19TB EC firmware (`01.01.00.16`), so they are intentionally omitted rather than simulated.
4. **DDC/CI Behind the Dock's MST Hub:** Monitors connected through the rear Thunderbolt USB-C direct DisplayPort tunnel (e.g., Dell UltraSharp USB-C monitors) support Apple Silicon `IOAVService` DDC/CI directly; monitors behind the dock's Synaptics MST hub may return a DP-AUX I2C error depending on monitor OSD settings and MST firmware.

---

## Project Layout

```text
.
├── Makefile                      # Top-level build & test orchestration
├── install.sh / uninstall.sh     # LaunchDaemon + /Applications installer/uninstaller
├── daemon/
│   ├── wd19tb-powerbutton.c      # v2 root LaunchDaemon (read-only HPM + privilege-dropped actions)
│   ├── wd19tb_config.{h,c}       # JSON config loader & gesture state machine
│   ├── wd19tb_ipc.{h,c}          # Non-blocking Unix domain socket NDJSON server
│   └── test_config_fsm.c         # C unit tests for config parser & gesture FSM
├── app/
│   ├── Package.swift             # SwiftPM manifest (Swift 6, macOS 15+, zero external deps)
│   ├── Sources/CDDCBridge/       # C bridge for AppleSMC, IOAVService DDC/CI & BSD Ethernet ioctl
│   ├── Sources/WD19TBKit/        # Models & hardware services (EC, IPC, SMC, USB, DDC, Audio, LAN)
│   ├── Sources/WD19TBControlCenter/  # Native SwiftUI Menu Bar popover + 6-tab Control Center UI
│   └── Tests/WD19TBKitTests/     # Swift unit tests & non-destructive live hardware probe
├── scripts/build-app.sh          # Release build, CoreGraphics .icns generator, .app bundler & signing
├── docs/ARCHITECTURE.md          # Hardware registers, EC protocol & IPC technical reference
└── docs/REVERSE_ENGINEERING.md   # Firmware disassembly notes, dead ends & macOS Silicon quirks
```

---

## License

Released under the [MIT License](LICENSE).
