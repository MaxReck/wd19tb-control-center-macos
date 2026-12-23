#include "wd19tb_config.h"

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

int main(void) {
    test_config_parsing();
    test_fsm_instant_short_and_long();
    test_fsm_double_press();
    printf("ALL DAEMON C TESTS PASSED\n");
    return 0;
}
