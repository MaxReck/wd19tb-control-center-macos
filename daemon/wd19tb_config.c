#include "wd19tb_config.h"

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void wd_config_defaults(WdButtonConfig *cfg) {
    memset(cfg, 0, sizeof(*cfg));
    cfg->enabled = true;
    cfg->short_press_awake = WD_ACTION_LOCK_AND_DISPLAY_SLEEP;
    cfg->short_press_asleep = WD_ACTION_WAKE_DISPLAYS;
    cfg->double_press_enabled = false;
    cfg->double_press_action = WD_ACTION_TOGGLE_MUTE;
    cfg->double_press_window_ms = 380;
    cfg->long_press_enabled = true;
    cfg->long_press_action = WD_ACTION_SYSTEM_SLEEP;
    cfg->long_press_ms = 1200;
    cfg->cooldown_ms = 500;
}

WdAction wd_action_from_string(const char *str) {
    if (!str) return WD_ACTION_NONE;
    if (strcmp(str, "none") == 0) return WD_ACTION_NONE;
    if (strcmp(str, "lock_and_display_sleep") == 0) return WD_ACTION_LOCK_AND_DISPLAY_SLEEP;
    if (strcmp(str, "display_sleep") == 0) return WD_ACTION_DISPLAY_SLEEP;
    if (strcmp(str, "wake_displays") == 0) return WD_ACTION_WAKE_DISPLAYS;
    if (strcmp(str, "lock_screen") == 0) return WD_ACTION_LOCK_SCREEN;
    if (strcmp(str, "system_sleep") == 0) return WD_ACTION_SYSTEM_SLEEP;
    if (strcmp(str, "toggle_mute") == 0) return WD_ACTION_TOGGLE_MUTE;
    if (strcmp(str, "toggle_caffeine") == 0) return WD_ACTION_TOGGLE_CAFFEINE;
    if (strcmp(str, "shortcut") == 0) return WD_ACTION_SHORTCUT;
    if (strcmp(str, "shell_command") == 0) return WD_ACTION_SHELL_COMMAND;
    if (strcmp(str, "test_only") == 0) return WD_ACTION_TEST_ONLY;
    return WD_ACTION_NONE;
}

const char *wd_action_to_string(WdAction action) {
    switch (action) {
    case WD_ACTION_NONE: return "none";
    case WD_ACTION_LOCK_AND_DISPLAY_SLEEP: return "lock_and_display_sleep";
    case WD_ACTION_DISPLAY_SLEEP: return "display_sleep";
    case WD_ACTION_WAKE_DISPLAYS: return "wake_displays";
    case WD_ACTION_LOCK_SCREEN: return "lock_screen";
    case WD_ACTION_SYSTEM_SLEEP: return "system_sleep";
    case WD_ACTION_TOGGLE_MUTE: return "toggle_mute";
    case WD_ACTION_TOGGLE_CAFFEINE: return "toggle_caffeine";
    case WD_ACTION_SHORTCUT: return "shortcut";
    case WD_ACTION_SHELL_COMMAND: return "shell_command";
    case WD_ACTION_TEST_ONLY: return "test_only";
    }
    return "none";
}

/* ---- Minimal strict recursive-descent JSON reader ---- */

typedef struct {
    const char *p;
} JsonCursor;

static void skip_ws(JsonCursor *c) {
    while (*c->p && (*c->p == ' ' || *c->p == '\t' || *c->p == '\r' || *c->p == '\n')) {
        c->p++;
    }
}

static bool parse_string(JsonCursor *c, char *out, size_t out_sz) {
    skip_ws(c);
    if (*c->p != '"') return false;
    c->p++;
    size_t n = 0;
    while (*c->p && *c->p != '"') {
        unsigned char ch = (unsigned char)*c->p++;
        if (ch == '\\') {
            if (!*c->p) return false;
            char esc = *c->p++;
            switch (esc) {
            case '"': ch = '"'; break;
            case '\\': ch = '\\'; break;
            case '/': ch = '/'; break;
            case 'b': ch = '\b'; break;
            case 'f': ch = '\f'; break;
            case 'n': ch = '\n'; break;
            case 'r': ch = '\r'; break;
            case 't': ch = '\t'; break;
            case 'u': {
                unsigned int code = 0;
                for (int i = 0; i < 4; i++) {
                    if (!isxdigit((unsigned char)c->p[i])) return false;
                    char h = c->p[i];
                    code <<= 4;
                    if (h >= '0' && h <= '9') code |= (unsigned int)(h - '0');
                    else if (h >= 'a' && h <= 'f') code |= (unsigned int)(h - 'a' + 10);
                    else code |= (unsigned int)(h - 'A' + 10);
                }
                c->p += 4;
                ch = (code < 0x80) ? (unsigned char)code : '?';
                break;
            }
            default: return false;
            }
        }
        if (out && out_sz > 0 && n + 1 < out_sz) {
            out[n++] = (char)ch;
        }
    }
    if (*c->p != '"') return false;
    c->p++;
    if (out && out_sz > 0) out[n] = '\0';
    return true;
}

static bool parse_bool(JsonCursor *c, bool *out) {
    skip_ws(c);
    if (strncmp(c->p, "true", 4) == 0) {
        c->p += 4;
        if (out) *out = true;
        return true;
    }
    if (strncmp(c->p, "false", 5) == 0) {
        c->p += 5;
        if (out) *out = false;
        return true;
    }
    return false;
}

static bool parse_int(JsonCursor *c, int *out) {
    skip_ws(c);
    if (!(*c->p == '-' || isdigit((unsigned char)*c->p))) return false;
    char *end = NULL;
    long v = strtol(c->p, &end, 10);
    if (end == c->p) return false;
    c->p = end;
    /* consume optional fractional/exponent part cleanly */
    if (*c->p == '.') {
        c->p++;
        while (isdigit((unsigned char)*c->p)) c->p++;
    }
    if (*c->p == 'e' || *c->p == 'E') {
        c->p++;
        if (*c->p == '+' || *c->p == '-') c->p++;
        while (isdigit((unsigned char)*c->p)) c->p++;
    }
    if (out) *out = (int)v;
    return true;
}

static bool skip_value(JsonCursor *c, int depth) {
    if (depth > 32) return false;
    skip_ws(c);
    char ch = *c->p;
    if (ch == '"') {
        return parse_string(c, NULL, 0);
    } else if (ch == '{') {
        c->p++;
        skip_ws(c);
        if (*c->p == '}') {
            c->p++;
            return true;
        }
        while (1) {
            if (!parse_string(c, NULL, 0)) return false;
            skip_ws(c);
            if (*c->p != ':') return false;
            c->p++;
            if (!skip_value(c, depth + 1)) return false;
            skip_ws(c);
            if (*c->p == ',') {
                c->p++;
                continue;
            }
            if (*c->p == '}') {
                c->p++;
                return true;
            }
            return false;
        }
    } else if (ch == '[') {
        c->p++;
        skip_ws(c);
        if (*c->p == ']') {
            c->p++;
            return true;
        }
        while (1) {
            if (!skip_value(c, depth + 1)) return false;
            skip_ws(c);
            if (*c->p == ',') {
                c->p++;
                continue;
            }
            if (*c->p == ']') {
                c->p++;
                return true;
            }
            return false;
        }
    } else if (strncmp(c->p, "true", 4) == 0) {
        c->p += 4;
        return true;
    } else if (strncmp(c->p, "false", 5) == 0) {
        c->p += 5;
        return true;
    } else if (strncmp(c->p, "null", 4) == 0) {
        c->p += 4;
        return true;
    } else if (ch == '-' || isdigit((unsigned char)ch)) {
        return parse_int(c, NULL);
    }
    return false;
}

static int clamp_int(int v, int lo, int hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static bool parse_string_map(JsonCursor *c,
                             char *short_awake, size_t sa_sz,
                             char *short_asleep, size_t sas_sz,
                             char *dbl, size_t d_sz,
                             char *lng, size_t l_sz) {
    skip_ws(c);
    if (*c->p != '{') return false;
    c->p++;
    skip_ws(c);
    if (*c->p == '}') {
        c->p++;
        return true;
    }
    while (1) {
        char key[64];
        if (!parse_string(c, key, sizeof(key))) return false;
        skip_ws(c);
        if (*c->p != ':') return false;
        c->p++;
        skip_ws(c);
        if (strcmp(key, "short_press_awake") == 0) {
            if (!parse_string(c, short_awake, sa_sz)) return false;
        } else if (strcmp(key, "short_press_asleep") == 0) {
            if (!parse_string(c, short_asleep, sas_sz)) return false;
        } else if (strcmp(key, "double_press") == 0) {
            if (!parse_string(c, dbl, d_sz)) return false;
        } else if (strcmp(key, "long_press") == 0) {
            if (!parse_string(c, lng, l_sz)) return false;
        } else {
            if (!skip_value(c, 1)) return false;
        }
        skip_ws(c);
        if (*c->p == ',') {
            c->p++;
            continue;
        }
        if (*c->p == '}') {
            c->p++;
            return true;
        }
        return false;
    }
}

static bool parse_button_object(JsonCursor *c, WdButtonConfig *cfg) {
    skip_ws(c);
    if (*c->p != '{') return false;
    c->p++;
    skip_ws(c);
    if (*c->p == '}') {
        c->p++;
        return true;
    }
    while (1) {
        char key[64];
        if (!parse_string(c, key, sizeof(key))) return false;
        skip_ws(c);
        if (*c->p != ':') return false;
        c->p++;
        skip_ws(c);

        if (strcmp(key, "enabled") == 0) {
            if (!parse_bool(c, &cfg->enabled)) return false;
        } else if (strcmp(key, "short_press_awake") == 0) {
            char val[64];
            if (!parse_string(c, val, sizeof(val))) return false;
            cfg->short_press_awake = wd_action_from_string(val);
        } else if (strcmp(key, "short_press_asleep") == 0) {
            char val[64];
            if (!parse_string(c, val, sizeof(val))) return false;
            cfg->short_press_asleep = wd_action_from_string(val);
        } else if (strcmp(key, "double_press_enabled") == 0) {
            if (!parse_bool(c, &cfg->double_press_enabled)) return false;
        } else if (strcmp(key, "double_press_action") == 0) {
            char val[64];
            if (!parse_string(c, val, sizeof(val))) return false;
            cfg->double_press_action = wd_action_from_string(val);
        } else if (strcmp(key, "double_press_window_ms") == 0) {
            int v = 380;
            if (!parse_int(c, &v)) return false;
            cfg->double_press_window_ms = clamp_int(v, 150, 1000);
        } else if (strcmp(key, "long_press_enabled") == 0) {
            if (!parse_bool(c, &cfg->long_press_enabled)) return false;
        } else if (strcmp(key, "long_press_action") == 0) {
            char val[64];
            if (!parse_string(c, val, sizeof(val))) return false;
            cfg->long_press_action = wd_action_from_string(val);
        } else if (strcmp(key, "long_press_ms") == 0) {
            int v = 1200;
            if (!parse_int(c, &v)) return false;
            cfg->long_press_ms = clamp_int(v, 400, 5000);
        } else if (strcmp(key, "cooldown_ms") == 0) {
            int v = 500;
            if (!parse_int(c, &v)) return false;
            cfg->cooldown_ms = clamp_int(v, 100, 5000);
        } else if (strcmp(key, "custom_commands") == 0) {
            if (!parse_string_map(c,
                                  cfg->cmd_short_awake, sizeof(cfg->cmd_short_awake),
                                  cfg->cmd_short_asleep, sizeof(cfg->cmd_short_asleep),
                                  cfg->cmd_double, sizeof(cfg->cmd_double),
                                  cfg->cmd_long, sizeof(cfg->cmd_long))) {
                return false;
            }
        } else if (strcmp(key, "custom_shortcuts") == 0) {
            if (!parse_string_map(c,
                                  cfg->shortcut_short_awake, sizeof(cfg->shortcut_short_awake),
                                  cfg->shortcut_short_asleep, sizeof(cfg->shortcut_short_asleep),
                                  cfg->shortcut_double, sizeof(cfg->shortcut_double),
                                  cfg->shortcut_long, sizeof(cfg->shortcut_long))) {
                return false;
            }
        } else {
            if (!skip_value(c, 1)) return false;
        }

        skip_ws(c);
        if (*c->p == ',') {
            c->p++;
            continue;
        }
        if (*c->p == '}') {
            c->p++;
            return true;
        }
        return false;
    }
}

bool wd_config_parse_json(const char *json, WdButtonConfig *out_cfg) {
    if (!json || !out_cfg) return false;
    WdButtonConfig tmp;
    wd_config_defaults(&tmp);

    JsonCursor c = { .p = json };
    skip_ws(&c);
    if (*c.p != '{') return false;
    c.p++;
    skip_ws(&c);
    if (*c.p != '}') {
        while (1) {
            char key[64];
            if (!parse_string(&c, key, sizeof(key))) return false;
            skip_ws(&c);
            if (*c.p != ':') return false;
            c.p++;
            skip_ws(&c);
            if (strcmp(key, "button") == 0) {
                if (!parse_button_object(&c, &tmp)) return false;
            } else {
                if (!skip_value(&c, 1)) return false;
            }
            skip_ws(&c);
            if (*c.p == ',') {
                c.p++;
                continue;
            }
            if (*c.p == '}') {
                c.p++;
                break;
            }
            return false;
        }
    } else {
        c.p++;
    }
    skip_ws(&c);
    if (*c.p != '\0') return false;

    *out_cfg = tmp;
    return true;
}

bool wd_config_load_file(const char *path, WdButtonConfig *out_cfg) {
    if (!path || !out_cfg) return false;
    FILE *fp = fopen(path, "rb");
    if (!fp) return false;
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return false;
    }
    long sz = ftell(fp);
    if (sz <= 0 || sz > 256 * 1024) {
        fclose(fp);
        return false;
    }
    rewind(fp);
    char *buf = malloc((size_t)sz + 1);
    if (!buf) {
        fclose(fp);
        return false;
    }
    size_t nr = fread(buf, 1, (size_t)sz, fp);
    fclose(fp);
    buf[nr] = '\0';
    bool ok = wd_config_parse_json(buf, out_cfg);
    free(buf);
    return ok;
}

/* ---- Gesture Finite State Machine ---- */

void wd_fsm_init(WdGestureFSM *fsm) {
    memset(fsm, 0, sizeof(*fsm));
    fsm->last_action_ms = -1000000LL;
}

void wd_fsm_on_down(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms) {
    if (fsm->pending_single &&
        cfg->double_press_enabled &&
        (now_ms - fsm->single_release_ms) <= cfg->double_press_window_ms) {
        fsm->in_double = true;
        fsm->pending_single = false;
    } else {
        fsm->in_double = false;
    }
    fsm->pressed = true;
    fsm->long_fired = false;
    fsm->press_ms = now_ms;
}

WdGestureResult wd_fsm_on_up(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms, bool test_mode) {
    WdGestureResult res = { WD_GESTURE_NONE, 0 };
    if (!fsm->pressed) return res;

    int64_t held = now_ms - fsm->press_ms;
    if (held < 0) held = 0;
    fsm->pressed = false;

    if (fsm->long_fired) {
        fsm->in_double = false;
        return res;
    }

    if (fsm->in_double) {
        fsm->in_double = false;
        if (test_mode || (now_ms - fsm->last_action_ms) >= cfg->cooldown_ms) {
            res.type = WD_GESTURE_DOUBLE;
            res.held_ms = held;
        }
        return res;
    }

    if (cfg->double_press_enabled) {
        fsm->pending_single = true;
        fsm->single_release_ms = now_ms;
        fsm->single_held_ms = held;
        return res;
    }

    if (test_mode || (now_ms - fsm->last_action_ms) >= cfg->cooldown_ms) {
        res.type = WD_GESTURE_SHORT;
        res.held_ms = held;
    }
    return res;
}

WdGestureResult wd_fsm_tick(WdGestureFSM *fsm, const WdButtonConfig *cfg, int64_t now_ms, bool test_mode) {
    WdGestureResult res = { WD_GESTURE_NONE, 0 };

    if (fsm->pressed && !fsm->long_fired && cfg->long_press_enabled) {
        int64_t held = now_ms - fsm->press_ms;
        if (held >= cfg->long_press_ms) {
            fsm->long_fired = true;
            fsm->in_double = false;
            fsm->pending_single = false;
            if (test_mode || (now_ms - fsm->last_action_ms) >= cfg->cooldown_ms) {
                res.type = WD_GESTURE_LONG;
                res.held_ms = held;
            }
            return res;
        }
    }

    if (!fsm->pressed && fsm->pending_single) {
        if ((now_ms - fsm->single_release_ms) >= cfg->double_press_window_ms) {
            fsm->pending_single = false;
            if (test_mode || (now_ms - fsm->last_action_ms) >= cfg->cooldown_ms) {
                res.type = WD_GESTURE_SHORT;
                res.held_ms = fsm->single_held_ms;
            }
            return res;
        }
    }

    return res;
}

void wd_fsm_mark_action_fired(WdGestureFSM *fsm, int64_t now_ms) {
    fsm->last_action_ms = now_ms;
}
