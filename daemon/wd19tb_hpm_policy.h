#ifndef WD19TB_HPM_POLICY_H
#define WD19TB_HPM_POLICY_H

#include <stdbool.h>
#include <stdint.h>

#define WD_ADO_POWER_BTN_PRESS    0x80000002u
#define WD_ADO_POWER_BTN_RELEASE  0x80000003u

#define WD_WAKE_SETTLE_MS         5000
#define WD_MATCH_DEBOUNCE_MS      1500
#define WD_SCAN_RETRY_INTERVAL_MS 2000
#define WD_SCAN_MAX_RETRIES       4
#define WD_MAX_SHORT_READ_STREAK  3

typedef struct {
    bool sleeping;
    bool awaiting_video_wake;
    int64_t wake_ready_ms;
    int64_t next_scan_ms;
    int scan_retries_left;
} WdPowerGate;

typedef enum {
    WD_READ_VALID_ADO = 0,
    WD_READ_NOISE,
    WD_READ_TRANSIENT_SHORT,
    WD_READ_FATAL_DISCONNECT
} WdReadClass;

void wd_power_gate_init(WdPowerGate *g, int64_t now_ms);
void wd_power_gate_on_will_sleep(WdPowerGate *g);
void wd_power_gate_on_will_not_sleep(WdPowerGate *g, int64_t now_ms);
void wd_power_gate_on_has_powered_on(WdPowerGate *g, int64_t now_ms, bool has_video_cap_api);
void wd_power_gate_on_hpm_matched(WdPowerGate *g, int64_t now_ms);
void wd_power_gate_on_attached(WdPowerGate *g);
void wd_power_gate_on_unexpected_disconnect(WdPowerGate *g, int64_t now_ms);

/*
 * Returns true if the daemon is allowed to open/use AppleHPMUserClient right now.
 * While awaiting_video_wake is set (after kIOMessageSystemWillSleep -> HasPoweredOn),
 * stays false during DarkWakes (video_cap_present == false) and during the post-wake
 * settle window, transitioning to true once settled with video capability present.
 */
bool wd_power_gate_can_use_hpm(WdPowerGate *g, int64_t now_ms, bool video_cap_present);

/*
 * Returns true when it is time to perform a bounded dock discovery scan,
 * consuming one retry slot and advancing next_scan_ms.
 */
bool wd_power_gate_should_scan(WdPowerGate *g, int64_t now_ms, bool video_cap_present);

/* Only downstream Thunderbolt dock HPM controllers have Route String > 0. */
bool wd_hpm_is_valid_dock_route(bool has_route, uint64_t route);

/* Returns true for Dell WD19TB Universal Power Button TX Alert ADO values. */
bool wd_hpm_is_button_ado(uint32_t ado);

/* Selects button-capable host port (Addr=1 or port carrying 0x80000002/3). */
bool wd_hpm_port_should_poll_button(uint64_t chip_addr, uint32_t initial_ado);

/*
 * Classifies a Reg 0x75 read:
 *  - kr != 0 -> WD_READ_FATAL_DISCONNECT
 *  - kr == 0 && rlen < 4 -> WD_READ_TRANSIENT_SHORT up to WD_MAX_SHORT_READ_STREAK,
 *    then WD_READ_FATAL_DISCONNECT
 *  - kr == 0 && rlen >= 4 -> resets streak; WD_READ_VALID_ADO if 0x80000002/3 else WD_READ_NOISE
 */
WdReadClass wd_hpm_classify_read(int kr, uint64_t rlen, uint32_t raw_ado, int *short_read_streak);

#endif /* WD19TB_HPM_POLICY_H */
