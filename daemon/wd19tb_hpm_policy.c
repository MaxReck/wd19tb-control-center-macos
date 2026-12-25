#include "wd19tb_hpm_policy.h"

#include <string.h>

void wd_power_gate_init(WdPowerGate *g, int64_t now_ms) {
    if (!g) return;
    memset(g, 0, sizeof(*g));
    g->sleeping = false;
    g->awaiting_video_wake = false;
    g->wake_ready_ms = now_ms;
    g->next_scan_ms = now_ms;
    g->scan_retries_left = WD_SCAN_MAX_RETRIES;
}

void wd_power_gate_on_will_sleep(WdPowerGate *g) {
    if (!g) return;
    g->sleeping = true;
    g->awaiting_video_wake = true;
    g->scan_retries_left = 0;
}

void wd_power_gate_on_will_not_sleep(WdPowerGate *g, int64_t now_ms) {
    if (!g) return;
    g->sleeping = false;
    g->awaiting_video_wake = false;
    g->wake_ready_ms = now_ms + 500;
    g->next_scan_ms = g->wake_ready_ms;
    g->scan_retries_left = WD_SCAN_MAX_RETRIES;
}

void wd_power_gate_on_has_powered_on(WdPowerGate *g, int64_t now_ms, bool has_video_cap_api) {
    if (!g) return;
    g->sleeping = false;
    g->awaiting_video_wake = has_video_cap_api;
    g->wake_ready_ms = now_ms + WD_WAKE_SETTLE_MS;
    g->next_scan_ms = g->wake_ready_ms;
    g->scan_retries_left = WD_SCAN_MAX_RETRIES;
}

void wd_power_gate_on_hpm_matched(WdPowerGate *g, int64_t now_ms) {
    if (!g || g->sleeping) return;
    int64_t target = now_ms + WD_MATCH_DEBOUNCE_MS;
    if (target < g->wake_ready_ms) {
        target = g->wake_ready_ms;
    }
    g->next_scan_ms = target;
    g->scan_retries_left = WD_SCAN_MAX_RETRIES;
}

void wd_power_gate_on_attached(WdPowerGate *g) {
    if (!g) return;
    g->scan_retries_left = 0;
}

void wd_power_gate_on_unexpected_disconnect(WdPowerGate *g, int64_t now_ms) {
    if (!g || g->sleeping) return;
    int64_t target = now_ms + WD_SCAN_RETRY_INTERVAL_MS;
    if (target < g->wake_ready_ms) {
        target = g->wake_ready_ms;
    }
    g->next_scan_ms = target;
    g->scan_retries_left = WD_SCAN_MAX_RETRIES;
}

bool wd_power_gate_can_use_hpm(WdPowerGate *g, int64_t now_ms, bool video_cap_present) {
    if (!g) return false;
    if (g->sleeping) return false;
    if (now_ms < g->wake_ready_ms) return false;

    if (g->awaiting_video_wake) {
        if (!video_cap_present) {
            return false;
        }
        g->awaiting_video_wake = false;
        if (g->scan_retries_left <= 0) {
            g->scan_retries_left = WD_SCAN_MAX_RETRIES;
        }
        if (g->next_scan_ms > now_ms) {
            g->next_scan_ms = now_ms;
        }
    }
    return true;
}

bool wd_power_gate_should_scan(WdPowerGate *g, int64_t now_ms, bool video_cap_present) {
    if (!wd_power_gate_can_use_hpm(g, now_ms, video_cap_present)) {
        return false;
    }
    if (g->scan_retries_left <= 0 || now_ms < g->next_scan_ms) {
        return false;
    }
    g->scan_retries_left--;
    g->next_scan_ms = now_ms + WD_SCAN_RETRY_INTERVAL_MS;
    return true;
}

bool wd_hpm_is_valid_dock_route(bool has_route, uint64_t route) {
    return has_route && route > 0;
}

bool wd_hpm_is_button_ado(uint32_t ado) {
    return ado == WD_ADO_POWER_BTN_PRESS || ado == WD_ADO_POWER_BTN_RELEASE;
}

bool wd_hpm_port_should_poll_button(uint64_t chip_addr, uint32_t initial_ado) {
    return wd_hpm_is_button_ado(initial_ado) || chip_addr == 1;
}

WdReadClass wd_hpm_classify_read(int kr, uint64_t rlen, uint32_t raw_ado, int *short_read_streak) {
    if (kr != 0) {
        if (short_read_streak) *short_read_streak = 0;
        return WD_READ_FATAL_DISCONNECT;
    }
    if (rlen < 4) {
        int streak = 1;
        if (short_read_streak) {
            (*short_read_streak)++;
            streak = *short_read_streak;
        }
        return (streak > WD_MAX_SHORT_READ_STREAK) ? WD_READ_FATAL_DISCONNECT : WD_READ_TRANSIENT_SHORT;
    }
    if (short_read_streak) *short_read_streak = 0;
    return wd_hpm_is_button_ado(raw_ado) ? WD_READ_VALID_ADO : WD_READ_NOISE;
}
