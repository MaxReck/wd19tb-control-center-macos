#include "wd19tb_config.h"
#include "wd19tb_hpm_policy.h"

#include <assert.h>
#include <stdio.h>
#include <string.h>

static void test_config_parsing(void) {
    WdButtonConfig cfg;
    const char *sample =
        "{\n"
        "  \"version\": 1,\n"
        "  \"button\": {\n"
        "    \"enabled\": true,\n"
        "    \"short_press_awake\": \"display_sleep\",\n"
        "    \"short_press_asleep\": \"wake_displays\",\n"
        "    \"double_press_enabled\": true,\n"
        "    \"double_press_action\": \"shortcut\",\n"
        "    \"double_press_window_ms\": 420,\n"
        "    \"long_press_enabled\": true,\n"
        "    \"long_press_action\": \"shell_command\",\n"
        "    \"long_press_ms\": 1500,\n"
        "    \"cooldown_ms\": 750,\n"
        "    \"custom_commands\": {\n"
        "      \"short_press_awake\": \"echo \\\"hi\\\"\",\n"
        "      \"long_press\": \"open -a Terminal\"\n"
        "    },\n"
        "    \"custom_shortcuts\": {\n"
        "      \"double_press\": \"Desk Scene\"\n"
        "    }\n"
        "  },\n"
        "  \"automations\": {\n"
        "    \"on_dock_audio_output\": \"Realtek USB2.0 Audio\",\n"
        "    \"nested\": [1, 2, true, null, {\"x\": \"y\"}]\n"
        "  }\n"
        "}\n";

    assert(wd_config_parse_json(sample, &cfg) == true);
    assert(cfg.enabled == true);
    assert(cfg.short_press_awake == WD_ACTION_DISPLAY_SLEEP);
    assert(cfg.short_press_asleep == WD_ACTION_WAKE_DISPLAYS);
    assert(cfg.double_press_enabled == true);
    assert(cfg.double_press_action == WD_ACTION_SHORTCUT);
    assert(cfg.double_press_window_ms == 420);
    assert(cfg.long_press_enabled == true);
    assert(cfg.long_press_action == WD_ACTION_SHELL_COMMAND);
    assert(cfg.long_press_ms == 1500);
    assert(cfg.cooldown_ms == 750);
    assert(strcmp(cfg.cmd_short_awake, "echo \"hi\"") == 0);
    assert(strcmp(cfg.cmd_long, "open -a Terminal") == 0);
    assert(strcmp(cfg.shortcut_double, "Desk Scene") == 0);

    /* Clamping & unknown action fallback */
    const char *edge =
        "{\"button\":{\"short_press_awake\":\"unknown_thing\",\"long_press_ms\":50,\"double_press_window_ms\":9999}}";
    assert(wd_config_parse_json(edge, &cfg) == true);
    assert(cfg.short_press_awake == WD_ACTION_NONE);
    assert(cfg.long_press_ms == 400);
    assert(cfg.double_press_window_ms == 1000);

    /* Malformed JSON must fail cleanly without mutating output */
    WdButtonConfig before = cfg;
    assert(wd_config_parse_json("{bad json", &cfg) == false);
    assert(cfg.long_press_ms == before.long_press_ms);
    printf("PASS: test_config_parsing\n");
}

static void test_fsm_instant_short_and_long(void) {
    WdButtonConfig cfg;
    wd_config_defaults(&cfg);
    cfg.double_press_enabled = false;
    cfg.long_press_enabled = true;
    cfg.long_press_ms = 1200;
    cfg.cooldown_ms = 500;

    WdGestureFSM fsm;
    wd_fsm_init(&fsm);

    /* Short press fires immediately on release */
    wd_fsm_on_down(&fsm, &cfg, 1000);
    assert(wd_fsm_tick(&fsm, &cfg, 1100, false).type == WD_GESTURE_NONE);
    WdGestureResult g = wd_fsm_on_up(&fsm, &cfg, 1120, false);
    assert(g.type == WD_GESTURE_SHORT);
    assert(g.held_ms == 120);
    wd_fsm_mark_action_fired(&fsm, 1120);

    /* Within cooldown (500ms) -> suppressed unless test_mode */
    wd_fsm_on_down(&fsm, &cfg, 1300);
    assert(wd_fsm_on_up(&fsm, &cfg, 1350, false).type == WD_GESTURE_NONE);

    /* Test mode bypasses cooldown */
    wd_fsm_on_down(&fsm, &cfg, 1400);
    assert(wd_fsm_on_up(&fsm, &cfg, 1460, true).type == WD_GESTURE_SHORT);

    /* Long press fires at >= 1200ms and suppresses release */
    wd_fsm_on_down(&fsm, &cfg, 3000);
    assert(wd_fsm_tick(&fsm, &cfg, 4199, false).type == WD_GESTURE_NONE);
    g = wd_fsm_tick(&fsm, &cfg, 4200, false);
    assert(g.type == WD_GESTURE_LONG);
    assert(g.held_ms == 1200);
    wd_fsm_mark_action_fired(&fsm, 4200);
    assert(wd_fsm_on_up(&fsm, &cfg, 4500, false).type == WD_GESTURE_NONE);
    printf("PASS: test_fsm_instant_short_and_long\n");
}

static void test_fsm_double_press(void) {
    WdButtonConfig cfg;
    wd_config_defaults(&cfg);
    cfg.double_press_enabled = true;
    cfg.double_press_window_ms = 380;
    cfg.cooldown_ms = 500;

    WdGestureFSM fsm;
    wd_fsm_init(&fsm);

    /* Single press waits for double_press_window_ms */
    wd_fsm_on_down(&fsm, &cfg, 1000);
    assert(wd_fsm_on_up(&fsm, &cfg, 1100, false).type == WD_GESTURE_NONE);
    assert(wd_fsm_tick(&fsm, &cfg, 1479, false).type == WD_GESTURE_NONE);
    WdGestureResult g = wd_fsm_tick(&fsm, &cfg, 1480, false);
    assert(g.type == WD_GESTURE_SHORT);
    assert(g.held_ms == 100);
    wd_fsm_mark_action_fired(&fsm, 1480);

    /* Double press within 380ms fires DOUBLE on second release */
    wd_fsm_on_down(&fsm, &cfg, 3000);
    assert(wd_fsm_on_up(&fsm, &cfg, 3080, false).type == WD_GESTURE_NONE);
    wd_fsm_on_down(&fsm, &cfg, 3250);
    g = wd_fsm_on_up(&fsm, &cfg, 3330, false);
    assert(g.type == WD_GESTURE_DOUBLE);
    assert(g.held_ms == 80);
    /* No trailing single press after double */
    assert(wd_fsm_tick(&fsm, &cfg, 4000, false).type == WD_GESTURE_NONE);
    printf("PASS: test_fsm_double_press\n");
}

static void test_hpm_route_and_port_selection(void) {
    /* Internal Mac ACE3 controllers have Route String == 0 or absent and MUST be skipped */
    assert(wd_hpm_is_valid_dock_route(false, 0) == false);
    assert(wd_hpm_is_valid_dock_route(false, 1) == false);
    assert(wd_hpm_is_valid_dock_route(true, 0) == false);
    assert(wd_hpm_is_valid_dock_route(true, 1) == true);
    assert(wd_hpm_is_valid_dock_route(true, 0x101) == true);

    /* Host port (Addr=1) or ADO-bearing port polls button; rear port (Addr=0, reg75=0) is telemetry-only */
    assert(wd_hpm_port_should_poll_button(0, 0x00000000u) == false);
    assert(wd_hpm_port_should_poll_button(1, WD_ADO_POWER_BTN_RELEASE) == true);
    assert(wd_hpm_port_should_poll_button(1, 0x00000000u) == true);
    assert(wd_hpm_port_should_poll_button(0, WD_ADO_POWER_BTN_RELEASE) == true);
    assert(wd_hpm_port_should_poll_button(0, WD_ADO_POWER_BTN_PRESS) == true);
    printf("PASS: test_hpm_route_and_port_selection\n");
}

static void test_hpm_read_noise_and_short_streak(void) {
    int streak = 0;

    /* Valid press & release ADO values */
    assert(wd_hpm_classify_read(0, 4, WD_ADO_POWER_BTN_PRESS, &streak) == WD_READ_VALID_ADO);
    assert(streak == 0);
    assert(wd_hpm_classify_read(0, 4, WD_ADO_POWER_BTN_RELEASE, &streak) == WD_READ_VALID_ADO);
    assert(streak == 0);

    /* Real bit-corrupted bus samples observed in daemon logs must be classified as noise */
    const uint32_t noise_samples[] = {
        0xfffff0c3u, 0xfffcc430u, 0xfff7bfffu, 0xffffc071u,
        0xc0083ffcu, 0x80000000u, 0xfdefbfffu, 0x00000003u, 0x00000000u
    };
    for (size_t i = 0; i < sizeof(noise_samples) / sizeof(noise_samples[0]); i++) {
        assert(wd_hpm_classify_read(0, 4, noise_samples[i], &streak) == WD_READ_NOISE);
        assert(streak == 0);
    }

    /* Up to WD_MAX_SHORT_READ_STREAK (3) transient short reads are tolerated; good read resets streak */
    assert(wd_hpm_classify_read(0, 0, 0, &streak) == WD_READ_TRANSIENT_SHORT);
    assert(streak == 1);
    assert(wd_hpm_classify_read(0, 1, 0, &streak) == WD_READ_TRANSIENT_SHORT);
    assert(streak == 2);
    assert(wd_hpm_classify_read(0, 4, WD_ADO_POWER_BTN_RELEASE, &streak) == WD_READ_VALID_ADO);
    assert(streak == 0);

    /* Exceeding max short-read streak triggers fatal disconnect */
    assert(wd_hpm_classify_read(0, 0, 0, &streak) == WD_READ_TRANSIENT_SHORT);
    assert(wd_hpm_classify_read(0, 1, 0, &streak) == WD_READ_TRANSIENT_SHORT);
    assert(wd_hpm_classify_read(0, 2, 0, &streak) == WD_READ_TRANSIENT_SHORT);
    assert(wd_hpm_classify_read(0, 0, 0, &streak) == WD_READ_FATAL_DISCONNECT);

    /* Non-zero IOKit kern_return_t (e.g. 0xe0074100) triggers immediate fatal disconnect */
    streak = 0;
    assert(wd_hpm_classify_read((int)0xe0074100u, 0, 0, &streak) == WD_READ_FATAL_DISCONNECT);
    assert(streak == 0);
    printf("PASS: test_hpm_read_noise_and_short_streak\n");
}

static void test_power_gate_sleep_darkwake_fullwake(void) {
    WdPowerGate g;
    wd_power_gate_init(&g, 1000);

    /* Startup allows bounded discovery (4 attempts spaced 2000ms apart), then stops polling */
    assert(wd_power_gate_should_scan(&g, 1000, true) == true);
    assert(wd_power_gate_should_scan(&g, 2999, true) == false);
    assert(wd_power_gate_should_scan(&g, 3000, true) == true);
    assert(wd_power_gate_should_scan(&g, 5000, true) == true);
    assert(wd_power_gate_should_scan(&g, 7000, true) == true);
    assert(wd_power_gate_should_scan(&g, 9000, true) == false);

    /* While awake and attached, display sleep (video_cap == false without SystemWillSleep) keeps HPM usable */
    wd_power_gate_on_attached(&g);
    assert(wd_power_gate_can_use_hpm(&g, 10000, false) == true);

    /* SystemWillSleep immediately blocks all HPM usage and ignores match events while asleep */
    wd_power_gate_on_will_sleep(&g);
    assert(wd_power_gate_can_use_hpm(&g, 20000, true) == false);
    assert(wd_power_gate_should_scan(&g, 20000, true) == false);
    wd_power_gate_on_hpm_matched(&g, 21000);
    assert(wd_power_gate_should_scan(&g, 25000, true) == false);

    /* DarkWake (SystemHasPoweredOn with video_cap == false): MUST stay closed even after 5s settle + match */
    wd_power_gate_on_has_powered_on(&g, 50000, true);
    assert(wd_power_gate_can_use_hpm(&g, 52000, false) == false);
    assert(wd_power_gate_can_use_hpm(&g, 56000, false) == false);
    wd_power_gate_on_hpm_matched(&g, 56500);
    assert(wd_power_gate_should_scan(&g, 60000, false) == false);

    /* DarkWake returns to sleep, then real Full Wake (video_cap == true) respects 5s Thunderbolt settle */
    wd_power_gate_on_will_sleep(&g);
    wd_power_gate_on_has_powered_on(&g, 100000, true);
    assert(wd_power_gate_can_use_hpm(&g, 100500, true) == false);
    assert(wd_power_gate_can_use_hpm(&g, 104999, true) == false);
    assert(wd_power_gate_should_scan(&g, 104999, true) == false);
    assert(wd_power_gate_should_scan(&g, 105000, true) == true);
    wd_power_gate_on_attached(&g);

    /* DarkWake promoted directly to Full Wake (video_cap flips true after settle) triggers attach */
    wd_power_gate_on_will_sleep(&g);
    wd_power_gate_on_has_powered_on(&g, 200000, true);
    assert(wd_power_gate_should_scan(&g, 220000, false) == false);
    assert(wd_power_gate_should_scan(&g, 230000, true) == true);

    /* SystemWillNotSleep recovers after 500ms */
    wd_power_gate_on_will_sleep(&g);
    wd_power_gate_on_will_not_sleep(&g, 300000);
    assert(wd_power_gate_should_scan(&g, 300499, true) == false);
    assert(wd_power_gate_should_scan(&g, 300500, true) == true);

    /* Hot-plug kIOFirstMatchNotification debounces 1500ms */
    wd_power_gate_on_attached(&g);
    wd_power_gate_on_hpm_matched(&g, 400000);
    assert(wd_power_gate_should_scan(&g, 401499, true) == false);
    assert(wd_power_gate_should_scan(&g, 401500, true) == true);

    /* Unexpected disconnect schedules bounded recovery after 2000ms */
    wd_power_gate_on_attached(&g);
    wd_power_gate_on_unexpected_disconnect(&g, 500000);
    assert(wd_power_gate_should_scan(&g, 501999, true) == false);
    assert(wd_power_gate_should_scan(&g, 502000, true) == true);

    printf("PASS: test_power_gate_sleep_darkwake_fullwake\n");
}

int main(void) {
    test_config_parsing();
    test_fsm_instant_short_and_long();
    test_fsm_double_press();
    test_hpm_route_and_port_selection();
    test_hpm_read_noise_and_short_streak();
    test_power_gate_sleep_darkwake_fullwake();
    printf("ALL DAEMON C TESTS PASSED\n");
    return 0;
}
