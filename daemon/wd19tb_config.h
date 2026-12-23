#ifndef WD19TB_CONFIG_H
#define WD19TB_CONFIG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define WD_DEFAULT_CONFIG_PATH "/Library/Application Support/WD19TBControlCenter/config.json"
#define WD_DEFAULT_SOCKET_PATH "/var/run/wd19tb-powerbutton.sock"

typedef enum {
    WD_ACTION_NONE = 0,
    WD_ACTION_LOCK_AND_DISPLAY_SLEEP,
    WD_ACTION_DISPLAY_SLEEP,
    WD_ACTION_WAKE_DISPLAYS,
    WD_ACTION_LOCK_SCREEN,
    WD_ACTION_SYSTEM_SLEEP,
    WD_ACTION_TOGGLE_MUTE,
    WD_ACTION_TOGGLE_CAFFEINE,
    WD_ACTION_SHORTCUT,
    WD_ACTION_SHELL_COMMAND,
    WD_ACTION_TEST_ONLY
} WdAction;

typedef struct {
    bool enabled;
    WdAction short_press_awake;
    WdAction short_press_asleep;
    bool double_press_enabled;
    WdAction double_press_action;
    int double_press_window_ms;
    bool long_press_enabled;
    WdAction long_press_action;
    int long_press_ms;
    int cooldown_ms;

    char cmd_short_awake[512];
    char cmd_short_asleep[512];
    char cmd_double[512];
    char cmd_long[512];

    char shortcut_short_awake[256];
    char shortcut_short_asleep[256];
    char shortcut_double[256];
    char shortcut_long[256];
} WdButtonConfig;

typedef enum {
    WD_GESTURE_NONE = 0,
    WD_GESTURE_SHORT,
    WD_GESTURE_DOUBLE,
    WD_GESTURE_LONG
} WdGestureType;

typedef struct {
    bool pressed;
    bool long_fired;
    bool in_double;
    int64_t press_ms;
    bool pending_single;
    int64_t single_release_ms;
    int64_t single_held_ms;
    int64_t last_action_ms;
} WdGestureFSM;

typedef struct {
    WdGestureType type;
    int64_t held_ms;
} WdGestureResult;

void wd_config_defaults(WdButtonConfig *cfg);
bool wd_config_parse_json(const char *json, WdButtonConfig *out_cfg);
bool wd_config_load_file(const char *path, WdButtonConfig *out_cfg);

WdAction wd_action_from_string(const char *str);
const char *wd_action_to_string(WdAction action);

void wd_fsm_init(WdGestureFSM *fsm);
void wd_fsm_on_down(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms);
WdGestureResult wd_fsm_on_up(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms, bool test_mode);
WdGestureResult wd_fsm_tick(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms, bool test_mode);
void wd_fsm_mark_action_fired(WdGestureFSM *fsm, int64_t now_ms);

#endif /* WD19TB_CONFIG_H */
