# Reverse-Engineering Notes & macOS Silicon Findings

This document records the complete hardware/firmware investigation and every macOS / Apple Silicon quirk encountered while building **Dell WD19TB Control Center**, including dead ends ruled out so future contributors don't have to rediscover them.

---

## 1. Why the WD19TB Power Button Doesn't Work Out-of-the-Box on macOS

### Dead Ends Ruled Out (and Why They Failed)

| Hypothesis / Approach | Live Result on macOS | Root Cause |
| --- | --- | --- |
| **USB HID passive listening** (`0x413c:0xb06e`, `0x413c:0xb06f`, `0x0bda:0x1100`) | Zero HID input reports on button press | On non-Dell hosts, the WD19TB EC does **not** emit USB HID power/consumer-control keys. |
| **USB-PD `SOP UVDM Update Count`** | Counter stayed static across button presses | Dell Custom Mode (`port0_dock_status` bit `0x08`) is only active with Dell laptops (`0x0041` on macOS = Thunderbolt active, Dell Custom Mode off). Without Dell Custom Mode, the dock does not emit Dell VDM button packets. |
| **`hpm0` `IOReport` interrupt watching** | `hpm0[0]` stayed constant (`hpm0[1]`/`[2]` only ticked once/min for LDCM) | macOS's `AppleHPM` masks incoming `AlertReceived` interrupts in the Mac ACE3 controller's `INT_MASK`. |
| **`IOCreatePlugInInterfaceForService` on `AppleHPMARMSPMI`** | Returned `0xe00002be` (`kIOReturnNoResources`) | `AppleHPMLib.plugin` is compiled `arm64e`-only and cannot be loaded into a standard `arm64` user process (and requires privileges). |
| **Unprivileged `IOServiceOpen(svc, ..., 0x2a, &conn)`** | Returned `0xe00002c2` (`kIOReturnBadArgument` / not privileged) | `AppleHPMUserClient::initWithTask` explicitly requires `IOUserClient::clientHasPrivilege(token, "root") == 0` **or** the `com.apple.USBCEntitlement` entitlement. |

### The Working Discovery

1. **EC Firmware Disassembly (`ec.bin`, v`01.01.00.16`, PIC32MX MIPS32 LE, load base `0x9D002000`):**
   - Button GPIO handler (`0x9d01904c`) reads `PORTB` bit 11 with a 20 ms debounce loop and calls `send_dock_event` (`0x9d011378`).
   - When Dell Custom Mode is inactive (non-Dell hosts, *"Universal Power Button"* introduced in EC fw ≥ `01.01.00.07`), the EC writes USB-PD 3.1 Extended Alert Data Objects (ADOs) into the host-port TI `TPS65988` PD controller **Register `0x75` (`TX Alert`)** and executes the 4CC command `"ALRT"`:
     - **`0x80000002`** (little-endian bytes `02 00 00 80`) while pressed
     - **`0x80000003`** (little-endian bytes `03 00 00 80`) when released
2. **Live Verification Without Root:**
   - Apple's signed `/usr/bin/hpmdiagnose` carries `com.apple.USBCEntitlement` and confirmed live `Route 1, Addr 1` `Reg 0x75` transitions (`0x03000080 → 0x02000080 → 0x03000080`) with zero false positives across >300 idle polls.
3. **SIP-Safe Direct UserClient Access (`AppleHPMLib.plugin` Disassembly):**
   - Disassembling `AppleHPMLib.plugin` (`startStatic` and `iecsRead`) showed that `IOServiceOpen(svc, mach_task_self(), 0x2a, &conn)` + `IOConnectCallScalarMethod(conn, 0, in[5], 5, out, &outCnt)` with `in = {chipAddr, reg, maxLen, vm_buf, 0}` works directly from a standard `root` LaunchDaemon with **SIP fully enabled**.
   - Polling `Reg 0x75` every 20 ms takes ~1 ms per read (<0.1% CPU) and stays 100% read-only.

---

## 2. Complete WD19TB EC I2C Command Map (from `ec.bin` `01.01.00.16`)

The WD19TB's Realtek RTS5487 USB 3.1 Gen2 hub (`0x413c:0xb06e`) exposes an unprivileged 192-byte HID-to-I2C bridge (`HUB_CMD_WRITE_DATA = 0x40`, `HUB_EXT_I2C_READ = 0xD6`, speed `250K | 0x80`). On this I2C bus (`fwupd` `dell-dock` targets):

- `0xEC` — Main Embedded Controller (PIC32MX)
- `0x72` — Synaptics VMM5330 DisplayPort MST Hub
- `0xA2` — Intel Titan Ridge Thunderbolt NVM

The dock's 3 Base PD controllers sit behind the EC's internal I2C master and are not directly addressable via `0x413c:0xb06e`.

### EC I2C Read Dispatcher (`0x9d016698`, commands `0x02`–`0x0f`)

| Cmd | Return Size | Meaning | Used by Control Center |
| --- | --- | --- | --- |
| `0x02` | `1 + 183` B (`0xb7`) | `EC_CMD_GET_DOCK_INFO` — header + up to 20 device entries (10 populated on WD19TB: EC, 3× Base PD, 2× Module PD, USB Gen2 Hub, USB Gen1 Hub, MST Hub, TBT) | Yes (read-only) |
| `0x03` | `1 + 103` B (`0x67`) | `EC_CMD_GET_DOCK_DATA` — dock config, type, PSU wattage (e.g. `180W`), module type, Board ID, `port0`/`port1` status, package version, serials, Service Tag, marketing name | Yes (read-only) |
| `0x04` | `1 + 1` B | EC I2C protocol version (returns `0x02`) | — |
| `0x05` | `1 + 1` B | `EC_CMD_GET_DOCK_TYPE` (returns `0x04` = Salomon / WD19) | Yes (read-only) |
| `0x06`–`0x0e` | `0` B | Unimplemented / no-op on read | — |
| `0x0f` | `1 + 1` B | `EC_GET_FW_UPDATE_STATUS` (`0` in progress, `1` complete/idle, `2` auth failed) | Yes (read-only) |

> **Key takeaway:** Dell's EC firmware does **not** expose fan RPM, fan curve override, internal thermal sensors, wall-side power draw, or power-button LED controls over I2C.

### EC I2C Write Dispatcher (`0x9d0164e8`, commands `0x01`–`0x0d` — Reference Only)

**None of these commands are ever invoked by this project** (documented solely for hardware completeness):

| Cmd | Handler VA | Function |
| --- | --- | --- |
| `0x01` | `0x9d01806c` | `EC_CMD_SET_DOCK_PKG` — commit package firmware version metadata |
| `0x09` | `0x9d017fcc` | Factory one-time 7-byte Service Tag programming (ignored if already set) |
| `0x0a` | `0x9d01657c` | `EC_CMD_MODIFY_LOCK` — toggle SPI flash write-protect GPIOs for firmware updates |
| `0x0b` | `0x9d016664` | `EC_CMD_RESET` — trigger EC firmware update activation/reset |
| `0x0c` | `0x9d01644c` | Hard power-rail GPIO shutdown + 500 ms delay (dock power cycle) |
| `0x0d` | `0x9d016680` | `EC_CMD_PASSIVE` — schedule passive reset/reboot on host disconnect |

---

## 3. macOS 27 & Apple Silicon Quirks Solved During Development

### 3.1 Detecting Display Sleep vs. Awake (Why v1 Worked for Off, Not On)
- **Broken on Apple Silicon:**
  - `IOMobileFramebufferAP` `IOPowerManagement.CurrentPowerState` stays `1` even after `pmset displaysleepnow` turns all screens off.
  - The Darwin notification `com.apple.iokit.hid.displayStatus` returns `state = 0` even while displays are on.
- **Working approach:**
  1. Fast-check `IOPMConnectionGetSystemCapabilities() & 0x2` (`kIOPMSystemPowerStateCapabilityVideo`).
  2. If bit `0x2` is still set, run a helper inside the console user's Aqua session (`/bin/launchctl asuser <uid>`) calling `CGGetOnlineDisplayList` + `CGDisplayIsAsleep()` on each display (returns asleep if all online displays report `CGDisplayIsAsleep == true`).
  3. Wake displays using `IOPMAssertionDeclareUserActivity(..., kIOPMUserActiveLocal, &aid)` + `/usr/bin/caffeinate -u -t 2`.
- **Note on deep sleep:** Because macOS masks USB-PD `Alert` interrupts on the Mac's ACE3, the dock button can only wake from **display sleep** (CPU still running—e.g. while a `PreventUserIdleSystemSleep` / Caffeine assertion is active), not from deep system sleep (`pmset sleepnow`) or cold power-off.

### 3.2 Built-In XDR Display 48-Bit `ProductID` Overflow
- In `IOMobileFramebufferShim` → `DisplayAttributes.ProductAttributes.ProductID`, external monitors report standard 16-bit EDID product IDs (e.g. `16295`, `16945`), **but the built-in Liquid Retina XDR panel reports a 48-bit integer** (e.g. `57403046442049` = `0x343531433041`) when awake (and may omit it while asleep).
- Casting directly with Swift `UInt32(intVal)` traps at runtime (`Not enough bits to represent the passed value`).
- **Fix:** Always read IORegistry numeric IDs via `(val as? NSNumber)?.uint64Value` and convert with `UInt32(truncatingIfNeeded:)` / `UInt16(truncatingIfNeeded:)`.

### 3.3 Apple Silicon `IOAVService` DDC/CI Framing, Timing & MST Behavior
- **Read sub-address MUST be `0x00`:** Writing a Get-VCP command uses `IOAVServiceWriteI2C(av, 0x37, 0x51, pkt, 4)`, **but reading the reply must call `IOAVServiceReadI2C(av, 0x37, 0x00, reply, 12)`**. Passing `0x51` as `dataAddress` on read injects a stray register write byte over DP-AUX I2C and corrupts or stalls the monitor's response buffer.
- **Single-write + multi-poll avoids pipeline lag:** Monitors like the Dell UltraSharp U2722DE take ~50–150 ms to prepare VCP replies; issuing a second write prematurely resets the monitor's DDC state machine and returns the write-packet tail (`01 12 ae`). Writing once and polling `IOAVServiceReadI2C` up to 5× at 50 ms intervals until the MCCS header (`0x6E 0x88 0x02 0x00 <vcp>`) and XOR checksum (`0x50 ^ reply[0..9] == reply[10]`) match cleanly reads Brightness (`0x10`), Contrast (`0x12`), and Input Source (`0x60`, e.g. `0x1B` = USB-C).
- **Direct DP Tunnel vs. MST Hub:** External displays connected to the WD19TB's **rear Thunderbolt USB-C port** (`dispext1`, direct DP tunnel) respond cleanly to `IOAVService` DDC/CI; displays behind the dock's **Synaptics VMM5330 MST hub** (`dispext0`) can return DP-AUX I2C error `-0x1feec000`.
- **Wake re-sync:** DDC probes are intentionally skipped while `CGDisplayIsAsleep` is true; subscribing to `NSWorkspace.screensDidWakeNotification` and `NSApplication.didChangeScreenParametersNotification` automatically refreshes sliders when monitors wake.

### 3.4 Real-Time Power Telemetry (`AppleSmartBattery` vs. `AppleSMC`) & USB Power Keys
- **`AppleSmartBattery` `PowerTelemetryData` is slow (~60 s cadence):** `SystemPowerIn`, `SystemCurrentIn`, and `SystemVoltageIn` in IORegistry remain static for ~60 seconds between SMC battery updates.
- **`AppleSMC` is real-time & unprivileged:** Opening `AppleSMC` (`IOServiceOpen(..., 0)`) and reading float keys `PDTR` (DC-In Watts), `VD0R` (DC-In Volts), `ID0R` (DC-In Amps), `PSTR` (System Total Watts), and `PPBR` (Battery Watts) updates at sub-second resolution with zero root privileges.
- **macOS 27 USB power allocation key:** Per-device USB bus allocation (in mA) is exposed on `IOUSBHostDevice` as **`"UsbPowerSinkAllocation"`** (e.g. `288`, `500`), rather than legacy `kUSBCurrentAllocation` / `Bus Power Available`.
- **Power topology reality:** Devices plugged into the dock's front/rear USB-C charging ports draw power directly from the dock's `180W` brick without traversing the Mac's SMC (and USB-C phones negotiating charging directly with the dock's Base PD controller may not populate `UsbPowerSinkAllocation`). Devices plugged into the Mac's own USB-C ports *do* appear both in `AppleSMC` `PDTR` and in `AppleSmartBattery` `PowerOutDetails`.

### 3.5 Privacy-Redacted MAC Addresses on macOS 27
- Calling `getifaddrs()` and reading `LLADDR(sockaddr_dl)` returns the redacted placeholder `02:00:00:00:00:00` on macOS 27.
- **Fix:** Read `"IOMACAddress"` (6-byte `CFData`) from the `IOEthernetInterface`'s parent `IOEthernetController` in IORegistry.
- Walking each `IOEthernetInterface`'s parent chain up to `AppleUSBXHCITR` and checking whether it sits under a `"Dell dock"` hub distinguishes the WD19TB's built-in Realtek RTL8153 RJ45 port from downstream monitor/hub Realtek RTL8153 NICs.

### 3.6 Daemon Privilege Boundary & Process Lifecycle Gotchas
- **Absolute executable path:** Always resolve the daemon binary with `_NSGetExecutablePath()` + `realpath()` before invoking `/bin/launchctl asuser <uid> <self> --<helper>` (never trust a relative `argv[0]`).
- **Strict privilege drop:** Before running `SACLockScreenImmediate`, CoreAudio mute, `/usr/bin/shortcuts`, or `/bin/zsh -lc` from a user-writable `config.json`, verify `target_uid != 0`, call `initgroups` + `setgid` + `setuid`, and assert `getuid() == target_uid && geteuid() == target_uid`.
- **Child reaping without breaking `waitpid`:** Never set `SIGCHLD` to `SIG_IGN` if the daemon also uses synchronous `waitpid()` (e.g. for `--check-display`); track async user-action PIDs in a small array and reap only those PIDs with `waitpid(pid, &st, WNOHANG)`.
- **Zero-latency IPC + self-pipe wakeup:** Replacing `usleep()` with `poll()` over the Unix domain socket, connected clients, and a non-blocking self-pipe (`FD_CLOEXEC`) preserves the 50 ms button polling cadence while waking in <1 ms on `SIGTERM`, sleep/wake, or dock termination events.
- **Zero-fork snapshots:** Periodic IPC snapshots use only the non-forking `IOPMConnectionGetSystemCapabilities() & 0x2` check; `/bin/launchctl asuser <uid> --check-display` is invoked strictly on physical short button presses.

### 3.7 Preventing `AppleHPMUserClient` & `IOThunderboltFamily` Kernel Panics
Holding an open `AppleHPMUserClient` (`0x2a`) connection across macOS sleep/wake or Thunderbolt unplug/reset triggers two fatal kernel panics on Apple Silicon (`macOS 27.3.1`, `T6041`):
1. **`Sleep transition timed out after 35 seconds ... Suspected bundle: com.apple.iokit.IOThunderboltFamily`:** Continuous `HPM_SEL_IECS_READ` traffic during DarkWake → Sleep transitions wedges Thunderbolt link power-down.
2. **`busy timeout[0], (60s): 'AppleHPMUserClient' @IOService.cpp:6140` (`watchdogd`):** Leaving `AppleHPMUserClient` open across sleep into an `acdetach` wake or unplug leaves the terminating `AppleHPMUserClient` stuck busy for 60 seconds.

**Mandatory mitigations implemented in `wd19tb-powerbutton`:**
- **Sleep/Wake lifecycle (`IORegisterForSystemPower`):** Synchronously close all `AppleHPMUserClient` handles under `hpm_lock` on `kIOMessageSystemWillSleep` *before* calling `IOAllowPowerChange`. On `kIOMessageSystemHasPoweredOn`, wait 5 seconds for Thunderbolt PCIe/HPM enumeration *and* require `kIOPMSystemPowerStateCapabilityVideo` (`caps & 0x2`) so overnight DarkWakes never open `AppleHPMUserClient`.
- **Immediate termination cleanup (`IOServiceAddInterestNotification`):** Subscribe to `kIOGeneralInterest` on each attached `AppleHPMIECS` service and immediately call `IOServiceClose()` on `kIOMessageServiceIsTerminated`, `kIOMessageServiceIsSuspended`, `kIOMessageServiceIsRequestingClose`, or `kIOMessageServiceWasClosed`.
- **Never touch internal Mac HPM controllers:** Reject any `AppleHPMIECS` without `Route String > 0` *before* `IOServiceOpen()`, and drive dock discovery via `kIOFirstMatchNotification` instead of unconditional 1.5 s polling.
- **Reduced bus traffic & I2C noise filtering:** Poll `Reg 0x75` only on the button-capable host port (`Addr=1`) at 50 ms (20 reads/sec vs. 100 reads/sec across both ports), refresh dual-port telemetry every 5 s only when a GUI client is connected, ignore transient non-ADO bit-flip samples, and tolerate up to 3 consecutive short reads (`kr=0, rlen<4`) before reconnecting.
