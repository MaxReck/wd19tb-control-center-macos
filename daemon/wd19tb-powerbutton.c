/*
 * wd19tb-powerbutton.c (v2 — Control Center Edition)
 *
 * Makes the physical power button on a Dell WD19TB / WD19TBS / WD22TB4
 * Thunderbolt dock work on macOS (Apple Silicon & Intel) and streams
 * strictly read-only TI TPS65988 PD telemetry & live button events to
 * WD19TB Control Center.app over a local Unix domain socket.
 *
 * Hardware Safety:
 *   100% READ-ONLY against AppleHPMIECS (only calls HPM_SEL_IECS_READ).
 *   Never writes to any dock PD or EC register.
 *
 * Privilege Boundary:
 *   Runs as root solely because AppleHPMUserClient requires root under SIP.
 *   All user-configured actions (lock screen, audio mute, macOS Shortcuts,
 *   custom shell commands) strictly drop privileges to the active console
 *   user (launchctl asuser <uid> + initgroups/setgid/setuid) before exec.
 */

#include "wd19tb_config.h"
#include "wd19tb_ipc.h"

#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <dlfcn.h>
#include <errno.h>
#include <grp.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

#define HPM_OPEN_TYPE          0x2a
#define HPM_SEL_IECS_READ      0
#define REG_STATUS             0x1a
#define REG_VERSION_STR        0x2f
#define REG_TX_SOURCE_CAPS     0x32
#define REG_ACTIVE_CONTRACT    0x34
#define REG_POWER_STATUS       0x3f
#define REG_DP_STATUS          0x58
#define REG_TX_ALERT           0x75
#define REG_DOCK_IDENTITY      0x77

#define ADO_POWER_BTN_PRESS    0x80000002u
#define ADO_POWER_BTN_RELEASE  0x80000003u

#define POLL_INTERVAL_MS       20
#define RECONNECT_INTERVAL_MS  1500
#define TELEMETRY_INTERVAL_MS  2000
#define MAX_PORTS              8
#define MAX_PDOS               7
#define MAX_EVENTS             64
#define MAX_ASYNC_PIDS         16

typedef struct {
    uint32_t raw;
    uint32_t voltage_mv;
    uint32_t current_ma;
    uint32_t watts_mw;
} DecodedPDO;

typedef struct {
    bool valid;
    char chip_fw[64];
    uint32_t status_lo;
    bool plug_present;
    uint8_t conn_state;
    uint8_t plug_orientation;
    uint8_t port_role;
    uint8_t data_role;
    uint8_t vbus_status;
    uint16_t power_status;
    uint8_t num_pdos;
    DecodedPDO pdos[MAX_PDOS];
    DecodedPDO active_pdo;
    bool dp_configured;
    bool dp_hpd_high;
    char dp_raw_hex[36];
    uint16_t dock_vid;
    uint16_t dock_pid;
    uint16_t dock_max_watts;
} TpsTelemetry;

typedef struct {
    io_connect_t conn;
    uint64_t chip_addr;
    uint64_t route_string;
    uint16_t pid;
    uint32_t prev_ado;
    bool initialized;
    WdGestureFSM fsm;
    TpsTelemetry telem;
} DockPort;

typedef struct {
    double ts;
    char kind[24];
    char detail[160];
    int64_t held_ms;
} EventRecord;

typedef struct {
    WdButtonConfig cfg;
    char config_path[PATH_MAX];
    bool has_cli_override;
    time_t config_mtime;
    int64_t start_ms;
    DockPort ports[MAX_PORTS];
    int port_count;
    bool cli_test_mode;
    bool caffeine_active;
    IOPMAssertionID caffeine_id;
    WdIpcServer ipc;
    EventRecord events[MAX_EVENTS];
    int event_head;
    int event_count;
    pid_t async_pids[MAX_ASYNC_PIDS];
} DaemonState;

static volatile sig_atomic_t g_running = 1;
static volatile sig_atomic_t g_reload_flag = 0;
static vm_address_t g_read_buf = 0;
static char g_self_path[PATH_MAX] = "/usr/local/bin/wd19tb-powerbutton";

static void on_signal(int sig) {
    if (sig == SIGHUP) {
        g_reload_flag = 1;
    } else {
        g_running = 0;
    }
}

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
}

static double wall_ts(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (double)tv.tv_sec + (double)tv.tv_usec / 1e6;
}

static void log_msg(const char *fmt, ...) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    struct tm tm;
    localtime_r(&tv.tv_sec, &tm);
    fprintf(stdout, "[%02d:%02d:%02d.%03d] ", tm.tm_hour, tm.tm_min, tm.tm_sec, (int)(tv.tv_usec / 1000));
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stdout, fmt, ap);
    va_end(ap);
    fprintf(stdout, "\n");
    fflush(stdout);
}

static void record_event(DaemonState *st, const char *kind, const char *detail, int64_t held_ms) {
    EventRecord *ev = &st->events[st->event_head];
    ev->ts = wall_ts();
    strncpy(ev->kind, kind ? kind : "", sizeof(ev->kind) - 1);
    ev->kind[sizeof(ev->kind) - 1] = '\0';
    strncpy(ev->detail, detail ? detail : "", sizeof(ev->detail) - 1);
    ev->detail[sizeof(ev->detail) - 1] = '\0';
    ev->held_ms = held_ms;
    st->event_head = (st->event_head + 1) % MAX_EVENTS;
    if (st->event_count < MAX_EVENTS) st->event_count++;
}

static kern_return_t iecs_read(io_connect_t conn, uint64_t chip_addr, uint8_t reg,
                               uint8_t *out_buf, size_t max_len, uint64_t *out_read_len) {
    if (!g_read_buf) {
        kern_return_t vr = vm_allocate(mach_task_self(), &g_read_buf, 64, VM_FLAGS_ANYWHERE);
        if (vr != KERN_SUCCESS) return vr;
    }
    if (max_len > 64) max_len = 64;

    uint64_t in[5] = {
        chip_addr,
        (uint64_t)reg,
        (uint64_t)max_len,
        (uint64_t)g_read_buf,
        0ULL,
    };
    uint64_t out[1] = {0};
    uint32_t out_cnt = 1;

    kern_return_t kr = IOConnectCallScalarMethod(conn, HPM_SEL_IECS_READ, in, 5, out, &out_cnt);
    if (kr == KERN_SUCCESS) {
        if (out_read_len) *out_read_len = (uint32_t)out[0];
        memcpy(out_buf, (const void *)g_read_buf, max_len);
    }
    return kr;
}

static void decode_fixed_pdo(uint32_t raw, DecodedPDO *out) {
    memset(out, 0, sizeof(*out));
    out->raw = raw;
    if (((raw >> 30) & 3u) == 0u) {
        out->voltage_mv = ((raw >> 10) & 0x3ffu) * 50u;
        out->current_ma = (raw & 0x3ffu) * 10u;
        out->watts_mw = (out->voltage_mv * out->current_ma) / 1000u;
    }
}

static void poll_port_telemetry(DockPort *p) {
    TpsTelemetry t;
    memset(&t, 0, sizeof(t));
    uint8_t buf[64];
    uint64_t rlen = 0;

    /* Reg 0x1a: Status */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_STATUS, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 4) {
        uint32_t s = 0;
        memcpy(&s, buf, 4);
        t.status_lo = s;
        t.plug_present = (s & 1u) != 0;
        t.conn_state = (uint8_t)((s >> 1) & 7u);
        t.plug_orientation = (uint8_t)((s >> 4) & 1u);
        t.port_role = (uint8_t)((s >> 5) & 1u);
        t.data_role = (uint8_t)((s >> 6) & 1u);
        t.vbus_status = (uint8_t)((s >> 20) & 3u);
        t.valid = true;
    }

    /* Reg 0x2f: Chip & PD FW version ASCII string */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_VERSION_STR, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen > 0) {
        size_t n = 0;
        for (size_t i = 0; i < rlen && i < sizeof(t.chip_fw) - 1; i++) {
            if (buf[i] == 0) break;
            if (buf[i] >= 32 && buf[i] < 127) {
                t.chip_fw[n++] = (char)buf[i];
            }
        }
        t.chip_fw[n] = '\0';
    }

    /* Reg 0x32: TX Source Capabilities */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_TX_SOURCE_CAPS, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 12) {
        uint8_t count = buf[0];
        if (count > MAX_PDOS) count = MAX_PDOS;
        t.num_pdos = 0;
        for (uint8_t k = 0; k < count; k++) {
            size_t off = 8u + (size_t)k * 4u;
            if (off + 4u > rlen) break;
            uint32_t raw = 0;
            memcpy(&raw, buf + off, 4);
            decode_fixed_pdo(raw, &t.pdos[t.num_pdos++]);
        }
    }

    /* Reg 0x34: Active Contract PDO */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_ACTIVE_CONTRACT, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 4) {
        uint32_t raw = 0;
        memcpy(&raw, buf, 4);
        decode_fixed_pdo(raw, &t.active_pdo);
    }

    /* Reg 0x3f: Power Status */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_POWER_STATUS, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 2) {
        t.power_status = (uint16_t)(buf[0] | (buf[1] << 8));
    }

    /* Reg 0x58: DisplayPort Status */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_DP_STATUS, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 16) {
        t.dp_configured = (buf[0] & 0x01u) != 0 && ((buf[0] & 0x02u) != 0 || buf[1] != 0 || buf[5] != 0);
        t.dp_hpd_high = (buf[13] & 0x01u) != 0 || (buf[9] != 0);
        size_t pos = 0;
        for (size_t i = 0; i < 16 && pos + 2 < sizeof(t.dp_raw_hex); i++) {
            pos += (size_t)snprintf(t.dp_raw_hex + pos, sizeof(t.dp_raw_hex) - pos, "%02x", buf[i]);
        }
    }

    /* Reg 0x77: Dell Dock Identity */
    memset(buf, 0, sizeof(buf));
    if (iecs_read(p->conn, p->chip_addr, REG_DOCK_IDENTITY, buf, sizeof(buf), &rlen) == KERN_SUCCESS && rlen >= 24) {
        t.dock_vid = (uint16_t)(buf[0] | (buf[1] << 8));
        t.dock_pid = (uint16_t)(buf[2] | (buf[3] << 8));
        t.dock_max_watts = (uint16_t)((buf[22] << 8) | buf[23]);
    }

    p->telem = t;
}

/* ---- Process spawning & strict privilege dropping ---- */

static int run_cmd_status(char *const argv[]) {
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, NULL, argv, environ);
    if (rc == 0 && pid > 0) {
        int status = 0;
        if (waitpid(pid, &status, 0) > 0 && WIFEXITED(status)) {
            return WEXITSTATUS(status);
        }
        return -1;
    }
    log_msg("posix_spawn(%s) failed: %s", argv[0], strerror(rc));
    return -1;
}

static void run_cmd(char *const argv[]) {
    (void)run_cmd_status(argv);
}

static void reap_async_children(DaemonState *st) {
    for (int i = 0; i < MAX_ASYNC_PIDS; i++) {
        if (st->async_pids[i] > 0) {
            int status = 0;
            pid_t r = waitpid(st->async_pids[i], &status, WNOHANG);
            if (r == st->async_pids[i] || (r < 0 && errno == ECHILD)) {
                st->async_pids[i] = 0;
            }
        }
    }
}

static void spawn_cmd_async(DaemonState *st, char *const argv[]) {
    reap_async_children(st);
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], NULL, NULL, argv, environ);
    if (rc != 0 || pid <= 0) {
        log_msg("async posix_spawn(%s) failed: %s", argv[0], strerror(rc));
        return;
    }
    for (int i = 0; i < MAX_ASYNC_PIDS; i++) {
        if (st->async_pids[i] <= 0) {
            st->async_pids[i] = pid;
            return;
        }
    }
}

static bool drop_to_uid_strict(uid_t target_uid, struct passwd *out_pw) {
    if (target_uid == 0) {
        fprintf(stderr, "Refusing to run user action as root (uid 0)\n");
        return false;
    }
    struct passwd *pw = getpwuid(target_uid);
    if (!pw) {
        fprintf(stderr, "getpwuid(%u) failed\n", (unsigned)target_uid);
        return false;
    }
    if (out_pw) *out_pw = *pw;
    if (geteuid() == 0) {
        if (initgroups(pw->pw_name, pw->pw_gid) != 0) return false;
        if (setgid(pw->pw_gid) != 0) return false;
        if (setuid(target_uid) != 0) return false;
    }
    if (getuid() != target_uid || geteuid() != target_uid) {
        fprintf(stderr, "Privilege drop verification failed\n");
        return false;
    }
    return true;
}

static int do_lock_screen_direct(uid_t target_uid) {
    if (!drop_to_uid_strict(target_uid, NULL)) return 1;
    void *lib = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY);
    if (!lib) {
        fprintf(stderr, "dlopen login.framework failed: %s\n", dlerror());
        return 1;
    }
    typedef void (*SACLockScreenImmediate_t)(void);
    SACLockScreenImmediate_t fn = (SACLockScreenImmediate_t)dlsym(lib, "SACLockScreenImmediate");
    if (!fn) {
        fprintf(stderr, "dlsym SACLockScreenImmediate failed\n");
        return 1;
    }
    fn();
    return 0;
}

static int do_check_display_direct(uid_t target_uid) {
    if (!drop_to_uid_strict(target_uid, NULL)) return 2;
    CGDirectDisplayID ids[16];
    uint32_t cnt = 0;
    CGError err = CGGetOnlineDisplayList(16, ids, &cnt);
    if (err != kCGErrorSuccess) {
        fprintf(stderr, "CGGetOnlineDisplayList failed: %d\n", (int)err);
        return 2;
    }
    if (cnt == 0) return 0;
    for (uint32_t i = 0; i < cnt; i++) {
        if (!CGDisplayIsAsleep(ids[i])) return 1;
    }
    return 0;
}

static int do_toggle_mute_direct(uid_t target_uid) {
    if (!drop_to_uid_strict(target_uid, NULL)) return 1;
    AudioDeviceID dev = kAudioObjectUnknown;
    UInt32 sz = sizeof(dev);
    AudioObjectPropertyAddress def_addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &def_addr, 0, NULL, &sz, &dev) != noErr ||
        dev == kAudioObjectUnknown) {
        return 1;
    }
    AudioObjectPropertyAddress mute_addr = {
        kAudioDevicePropertyMute,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    if (!AudioObjectHasProperty(dev, &mute_addr)) {
        mute_addr.mElement = 1;
    }
    UInt32 muted = 0;
    sz = sizeof(muted);
    if (AudioObjectGetPropertyData(dev, &mute_addr, 0, NULL, &sz, &muted) != noErr) {
        return 1;
    }
    muted = muted ? 0 : 1;
    OSStatus st = AudioObjectSetPropertyData(dev, &mute_addr, 0, NULL, sizeof(muted), &muted);
    return (st == noErr) ? 0 : 1;
}

static int do_run_shortcut_direct(uid_t target_uid, const char *name) {
    struct passwd pw;
    if (!name || !*name) return 1;
    if (!drop_to_uid_strict(target_uid, &pw)) return 1;
    setenv("HOME", pw.pw_dir, 1);
    setenv("USER", pw.pw_name, 1);
    setenv("LOGNAME", pw.pw_name, 1);
    (void)chdir(pw.pw_dir);
    char *argv[] = { "/usr/bin/shortcuts", "run", (char *)name, NULL };
    execv("/usr/bin/shortcuts", argv);
    _exit(127);
}

static int do_run_shell_direct(uid_t target_uid, const char *cmd) {
    struct passwd pw;
    if (!cmd || !*cmd) return 1;
    if (!drop_to_uid_strict(target_uid, &pw)) return 1;
    setenv("HOME", pw.pw_dir, 1);
    setenv("USER", pw.pw_name, 1);
    setenv("LOGNAME", pw.pw_name, 1);
    setenv("PATH", "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", 1);
    (void)chdir(pw.pw_dir);
    char *argv[] = { "/bin/zsh", "-lc", (char *)cmd, NULL };
    execv("/bin/zsh", argv);
    _exit(127);
}

static bool get_console_uid(uid_t *out_uid) {
    struct stat st;
    if (stat("/dev/console", &st) != 0 || st.st_uid == 0) return false;
    *out_uid = st.st_uid;
    return true;
}

static void lock_console_user(void) {
    uid_t uid = 0;
    if (!get_console_uid(&uid)) {
        log_msg("No non-root console user logged in; skipping lock");
        return;
    }
    char uid_str[32];
    snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)uid);
    char *argv[] = { "/bin/launchctl", "asuser", uid_str, g_self_path, "--lock-screen", uid_str, NULL };
    run_cmd(argv);
}

static void toggle_mute_console_user(DaemonState *st) {
    uid_t uid = 0;
    if (!get_console_uid(&uid)) return;
    char uid_str[32];
    snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)uid);
    char *argv[] = { "/bin/launchctl", "asuser", uid_str, g_self_path, "--toggle-mute", uid_str, NULL };
    spawn_cmd_async(st, argv);
}

static void run_shortcut_console_user(DaemonState *st, const char *name) {
    uid_t uid = 0;
    if (!name || !*name || !get_console_uid(&uid)) return;
    char uid_str[32];
    snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)uid);
    char *argv[] = { "/bin/launchctl", "asuser", uid_str, g_self_path, "--run-shortcut", uid_str, (char *)name, NULL };
    spawn_cmd_async(st, argv);
}

static void run_shell_console_user(DaemonState *st, const char *cmd) {
    uid_t uid = 0;
    if (!cmd || !*cmd || !get_console_uid(&uid)) return;
    char uid_str[32];
    snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)uid);
    char *argv[] = { "/bin/launchctl", "asuser", uid_str, g_self_path, "--run-shell", uid_str, (char *)cmd, NULL };
    spawn_cmd_async(st, argv);
}

static bool displays_are_awake(bool verbose_log) {
    typedef uint32_t (*IOPMConnectionGetSystemCapabilities_t)(void);
    static IOPMConnectionGetSystemCapabilities_t get_caps = NULL;
    static bool resolved = false;
    if (!resolved) {
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (iokit) {
            get_caps = (IOPMConnectionGetSystemCapabilities_t)dlsym(iokit, "IOPMConnectionGetSystemCapabilities");
        }
        resolved = true;
    }
    uint32_t caps = 0;
    if (get_caps) {
        caps = get_caps();
        if ((caps & 0x2u) == 0) {
            if (verbose_log) log_msg("Display state: ASLEEP (IOPM caps=0x%x)", caps);
            return false;
        }
    }

    uid_t uid = 0;
    if (get_console_uid(&uid)) {
        char uid_str[32];
        snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)uid);
        char *argv[] = { "/bin/launchctl", "asuser", uid_str, g_self_path, "--check-display", uid_str, NULL };
        int rc = run_cmd_status(argv);
        if (rc == 0) {
            if (verbose_log) log_msg("Display state: ASLEEP (CGDisplayIsAsleep=1, IOPM caps=0x%x)", caps);
            return false;
        }
        if (rc == 1) {
            if (verbose_log) log_msg("Display state: AWAKE (CGDisplayIsAsleep=0, IOPM caps=0x%x)", caps);
            return true;
        }
        if (verbose_log) log_msg("Display state: CG check returned %d (IOPM caps=0x%x), assuming awake", rc, caps);
    }
    return true;
}

static void wake_displays(void) {
    log_msg("Action: wake displays");
    IOPMAssertionID aid = 0;
    IOReturn kr = IOPMAssertionDeclareUserActivity(CFSTR("Dell WD19TB Power Button Wake"),
                                                   kIOPMUserActiveLocal, &aid);
    if (kr != kIOReturnSuccess) {
        log_msg("IOPMAssertionDeclareUserActivity returned 0x%x", kr);
    }
    char *argv[] = { "/usr/bin/caffeinate", "-u", "-t", "2", NULL };
    run_cmd(argv);
    if (aid != 0) {
        IOPMAssertionRelease(aid);
    }
}

static void set_caffeine(DaemonState *st, bool enable) {
    if (enable && !st->caffeine_active) {
        IOPMAssertionID id = 0;
        IOReturn kr = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep,
            kIOPMAssertionLevelOn,
            CFSTR("WD19TB Control Center Keep Awake"),
            &id
        );
        if (kr == kIOReturnSuccess) {
            st->caffeine_id = id;
            st->caffeine_active = true;
            log_msg("Caffeine enabled (assertion id=%u)", (unsigned)id);
        }
    } else if (!enable && st->caffeine_active) {
        if (st->caffeine_id != 0) {
            IOPMAssertionRelease(st->caffeine_id);
        }
        st->caffeine_id = 0;
        st->caffeine_active = false;
        log_msg("Caffeine disabled");
    }
}

static void execute_action(DaemonState *st, WdAction action, const char *shortcut_name, const char *shell_cmd) {
    switch (action) {
    case WD_ACTION_NONE:
    case WD_ACTION_TEST_ONLY:
        break;
    case WD_ACTION_LOCK_AND_DISPLAY_SLEEP: {
        log_msg("Action: lock screen + display sleep");
        lock_console_user();
        usleep(150000);
        char *argv[] = { "/usr/bin/pmset", "displaysleepnow", NULL };
        run_cmd(argv);
        break;
    }
    case WD_ACTION_DISPLAY_SLEEP: {
        log_msg("Action: display sleep");
        char *argv[] = { "/usr/bin/pmset", "displaysleepnow", NULL };
        run_cmd(argv);
        break;
    }
    case WD_ACTION_WAKE_DISPLAYS:
        wake_displays();
        break;
    case WD_ACTION_LOCK_SCREEN:
        log_msg("Action: lock screen");
        lock_console_user();
        break;
    case WD_ACTION_SYSTEM_SLEEP: {
        log_msg("Action: system sleep (pmset sleepnow)");
        char *argv[] = { "/usr/bin/pmset", "sleepnow", NULL };
        run_cmd(argv);
        break;
    }
    case WD_ACTION_TOGGLE_MUTE:
        log_msg("Action: toggle audio mute");
        toggle_mute_console_user(st);
        break;
    case WD_ACTION_TOGGLE_CAFFEINE:
        set_caffeine(st, !st->caffeine_active);
        break;
    case WD_ACTION_SHORTCUT:
        log_msg("Action: run macOS Shortcut '%s'", shortcut_name ? shortcut_name : "");
        run_shortcut_console_user(st, shortcut_name);
        break;
    case WD_ACTION_SHELL_COMMAND:
        log_msg("Action: run user shell command");
        run_shell_console_user(st, shell_cmd);
        break;
    }
}

/* ---- Snapshot JSON Serialization ---- */

static size_t build_snapshot_json(DaemonState *st, char *out, size_t out_sz) {
    bool any_pressed = false;
    for (int i = 0; i < st->port_count; i++) {
        if (st->ports[i].fsm.pressed) any_pressed = true;
    }
    bool test_mode = st->cli_test_mode || wd_ipc_any_test_mode(&st->ipc);
    int64_t uptime_s = (now_ms() - st->start_ms) / 1000LL;
    bool awake = displays_are_awake(false);

    size_t pos = 0;
    pos += (size_t)snprintf(out + pos, out_sz - pos,
        "{\"type\":\"snapshot\",\"ts\":%.3f,\"pid\":%d,\"uptime_s\":%lld,"
        "\"dock_connected\":%s,\"button_pressed\":%s,\"test_mode\":%s,"
        "\"caffeine_active\":%s,\"displays_awake\":%s,\"config_enabled\":%s,\"ports\":[",
        wall_ts(), (int)getpid(), (long long)uptime_s,
        st->port_count > 0 ? "true" : "false",
        any_pressed ? "true" : "false",
        test_mode ? "true" : "false",
        st->caffeine_active ? "true" : "false",
        awake ? "true" : "false",
        st->cfg.enabled ? "true" : "false");

    for (int i = 0; i < st->port_count && pos + 512 < out_sz; i++) {
        DockPort *p = &st->ports[i];
        TpsTelemetry *t = &p->telem;
        char fw_esc[128];
        wd_json_escape(t->chip_fw, fw_esc, sizeof(fw_esc));
        if (i > 0) pos += (size_t)snprintf(out + pos, out_sz - pos, ",");
        pos += (size_t)snprintf(out + pos, out_sz - pos,
            "{\"route\":%llu,\"addr\":%llu,\"pid\":%u,\"reg75\":\"0x%08x\","
            "\"valid\":%s,\"chip_fw\":\"%s\",\"plug_present\":%s,\"conn_state\":%u,"
            "\"plug_orientation\":%u,\"port_role\":%u,\"data_role\":%u,\"vbus_status\":%u,"
            "\"power_status\":\"0x%04x\",\"dp_configured\":%s,\"dp_hpd_high\":%s,"
            "\"dp_raw_hex\":\"%s\",\"dock_max_watts\":%u,"
            "\"active_pdo\":{\"raw\":\"0x%08x\",\"voltage_mv\":%u,\"current_ma\":%u,\"watts_mw\":%u},\"pdos\":[",
            (unsigned long long)p->route_string,
            (unsigned long long)p->chip_addr,
            (unsigned)p->pid,
            p->prev_ado,
            t->valid ? "true" : "false",
            fw_esc,
            t->plug_present ? "true" : "false",
            (unsigned)t->conn_state,
            (unsigned)t->plug_orientation,
            (unsigned)t->port_role,
            (unsigned)t->data_role,
            (unsigned)t->vbus_status,
            (unsigned)t->power_status,
            t->dp_configured ? "true" : "false",
            t->dp_hpd_high ? "true" : "false",
            t->dp_raw_hex,
            (unsigned)t->dock_max_watts,
            t->active_pdo.raw, t->active_pdo.voltage_mv, t->active_pdo.current_ma, t->active_pdo.watts_mw);
        for (uint8_t k = 0; k < t->num_pdos && pos + 128 < out_sz; k++) {
            if (k > 0) pos += (size_t)snprintf(out + pos, out_sz - pos, ",");
            pos += (size_t)snprintf(out + pos, out_sz - pos,
                "{\"raw\":\"0x%08x\",\"voltage_mv\":%u,\"current_ma\":%u,\"watts_mw\":%u}",
                t->pdos[k].raw, t->pdos[k].voltage_mv, t->pdos[k].current_ma, t->pdos[k].watts_mw);
        }
        pos += (size_t)snprintf(out + pos, out_sz - pos, "]}");
    }

    pos += (size_t)snprintf(out + pos, out_sz - pos, "],\"recent_events\":[");
    int start = (st->event_head - st->event_count + MAX_EVENTS) % MAX_EVENTS;
    for (int i = 0; i < st->event_count && pos + 256 < out_sz; i++) {
        EventRecord *ev = &st->events[(start + i) % MAX_EVENTS];
        char det_esc[320];
        wd_json_escape(ev->detail, det_esc, sizeof(det_esc));
        if (i > 0) pos += (size_t)snprintf(out + pos, out_sz - pos, ",");
        pos += (size_t)snprintf(out + pos, out_sz - pos,
            "{\"ts\":%.3f,\"kind\":\"%s\",\"detail\":\"%s\",\"held_ms\":%lld}",
            ev->ts, ev->kind, det_esc, (long long)ev->held_ms);
    }
    pos += (size_t)snprintf(out + pos, out_sz - pos, "]}");
    return pos;
}

static void broadcast_snapshot(DaemonState *st) {
    if (wd_ipc_client_count(&st->ipc) == 0) return;
    static char buf[32768];
    build_snapshot_json(st, buf, sizeof(buf));
    wd_ipc_broadcast(&st->ipc, buf);
}

static void send_snapshot_to(DaemonState *st, int client_idx) {
    static char buf[32768];
    build_snapshot_json(st, buf, sizeof(buf));
    wd_ipc_send_client(&st->ipc, client_idx, buf);
}

static void reload_config_if_needed(DaemonState *st, bool force) {
    if (st->has_cli_override) return;
    struct stat sb;
    if (stat(st->config_path, &sb) != 0) return;
    if (!force && sb.st_mtime == st->config_mtime) return;
    WdButtonConfig loaded;
    if (wd_config_load_file(st->config_path, &loaded)) {
        st->cfg = loaded;
        st->config_mtime = sb.st_mtime;
        log_msg("Loaded config from %s (enabled=%d, short_awake=%s, double=%d, long=%d/%dms)",
                st->config_path, st->cfg.enabled,
                wd_action_to_string(st->cfg.short_press_awake),
                st->cfg.double_press_enabled,
                st->cfg.long_press_enabled, st->cfg.long_press_ms);
        record_event(st, "config", "Configuration reloaded", 0);
        broadcast_snapshot(st);
    } else {
        log_msg("WARNING: Failed to parse %s — keeping active configuration", st->config_path);
    }
}

/* ---- IPC Command Handler (strictly allowlisted) ---- */

static void on_ipc_connect(WdIpcServer *srv, int client_idx, void *ctx) {
    (void)srv;
    DaemonState *st = (DaemonState *)ctx;
    for (int i = 0; i < st->port_count; i++) {
        poll_port_telemetry(&st->ports[i]);
    }
    send_snapshot_to(st, client_idx);
}

static void on_ipc_disconnect(WdIpcServer *srv, void *ctx) {
    (void)srv;
    DaemonState *st = (DaemonState *)ctx;
    broadcast_snapshot(st);
}

static void on_ipc_cmd(WdIpcServer *srv, int client_idx, const char *line, void *ctx) {
    DaemonState *st = (DaemonState *)ctx;
    if (strstr(line, "\"cmd\":\"snapshot\"") || strstr(line, "\"cmd\": \"snapshot\"")) {
        for (int i = 0; i < st->port_count; i++) {
            poll_port_telemetry(&st->ports[i]);
        }
        send_snapshot_to(st, client_idx);
    } else if (strstr(line, "\"cmd\":\"reload\"") || strstr(line, "\"cmd\": \"reload\"")) {
        reload_config_if_needed(st, true);
    } else if (strstr(line, "\"cmd\":\"set_test_mode\"") || strstr(line, "\"cmd\": \"set_test_mode\"")) {
        bool en = (strstr(line, "true") != NULL);
        srv->clients[client_idx].wants_test_mode = en;
        log_msg("IPC client %d set test_mode=%s", client_idx, en ? "true" : "false");
        record_event(st, "test_mode", en ? "Live test mode enabled" : "Live test mode disabled", 0);
        broadcast_snapshot(st);
    } else if (strstr(line, "\"cmd\":\"set_caffeine\"") || strstr(line, "\"cmd\": \"set_caffeine\"")) {
        bool en = (strstr(line, "true") != NULL);
        set_caffeine(st, en);
        broadcast_snapshot(st);
    } else if (strstr(line, "\"cmd\":\"trigger_action\"") || strstr(line, "\"cmd\": \"trigger_action\"")) {
        /* Only allow safe built-in actions via IPC trigger_action (never arbitrary shell commands!) */
        if (strstr(line, "lock_and_display_sleep")) {
            execute_action(st, WD_ACTION_LOCK_AND_DISPLAY_SLEEP, NULL, NULL);
        } else if (strstr(line, "display_sleep")) {
            execute_action(st, WD_ACTION_DISPLAY_SLEEP, NULL, NULL);
        } else if (strstr(line, "wake_displays")) {
            execute_action(st, WD_ACTION_WAKE_DISPLAYS, NULL, NULL);
        } else if (strstr(line, "lock_screen")) {
            execute_action(st, WD_ACTION_LOCK_SCREEN, NULL, NULL);
        } else if (strstr(line, "system_sleep")) {
            execute_action(st, WD_ACTION_SYSTEM_SLEEP, NULL, NULL);
        } else if (strstr(line, "toggle_mute")) {
            execute_action(st, WD_ACTION_TOGGLE_MUTE, NULL, NULL);
        } else if (strstr(line, "toggle_caffeine")) {
            execute_action(st, WD_ACTION_TOGGLE_CAFFEINE, NULL, NULL);
        }
        broadcast_snapshot(st);
    }
}

/* ---- Dock Discovery ---- */

static void close_ports(DockPort *ports, int *count) {
    for (int i = 0; i < *count; i++) {
        bool shared = false;
        for (int j = 0; j < i; j++) {
            if (ports[j].conn == ports[i].conn) {
                shared = true;
                break;
            }
        }
        if (!shared && ports[i].conn) {
            IOServiceClose(ports[i].conn);
        }
    }
    *count = 0;
}

static bool is_dell_dock_reg77(const uint8_t *buf, uint64_t rlen) {
    if (rlen < 8) return false;
    return (buf[0] == 0x3c && buf[1] == 0x41);
}

static int discover_dock_ports(DockPort *ports, int max_ports, bool *perm_error) {
    *perm_error = false;
    CFMutableDictionaryRef match = IOServiceMatching("AppleHPMIECS");
    if (!match) return 0;

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) != KERN_SUCCESS) {
        return 0;
    }

    int count = 0;
    io_service_t svc;
    while ((svc = IOIteratorNext(it)) != 0 && count < max_ports) {
        uint64_t route = 0;
        CFTypeRef rprop = IORegistryEntryCreateCFProperty(svc, CFSTR("Route String"), kCFAllocatorDefault, 0);
        if (rprop && CFGetTypeID(rprop) == CFNumberGetTypeID()) {
            CFNumberGetValue((CFNumberRef)rprop, kCFNumberSInt64Type, &route);
        }
        if (rprop) CFRelease(rprop);

        io_connect_t conn = 0;
        kern_return_t kr = IOServiceOpen(svc, mach_task_self(), HPM_OPEN_TYPE, &conn);
        if (kr != KERN_SUCCESS) {
            if (kr == kIOReturnNotPrivileged || kr == kIOReturnBadArgument) {
                *perm_error = true;
            }
            IOObjectRelease(svc);
            continue;
        }

        int added_for_svc = 0;
        io_iterator_t children = 0;
        if (IORegistryEntryGetChildIterator(svc, kIOServicePlane, &children) == KERN_SUCCESS) {
            io_registry_entry_t child;
            while ((child = IOIteratorNext(children)) != 0 && count < max_ports) {
                uint64_t addr = 0;
                CFTypeRef aprop = IORegistryEntryCreateCFProperty(child, CFSTR("Address"), kCFAllocatorDefault, 0);
                if (aprop && CFGetTypeID(aprop) == CFNumberGetTypeID()) {
                    CFNumberGetValue((CFNumberRef)aprop, kCFNumberSInt64Type, &addr);
                    uint8_t idbuf[64] = {0};
                    uint64_t idlen = 0;
                    if (iecs_read(conn, addr, REG_DOCK_IDENTITY, idbuf, sizeof(idbuf), &idlen) == KERN_SUCCESS &&
                        is_dell_dock_reg77(idbuf, idlen)) {
                        uint16_t pid = (uint16_t)(idbuf[2] | (idbuf[3] << 8));
                        uint8_t abuf[64] = {0};
                        uint64_t alen = 0;
                        uint32_t cur_ado = 0;
                        if (iecs_read(conn, addr, REG_TX_ALERT, abuf, sizeof(abuf), &alen) == KERN_SUCCESS && alen >= 4) {
                            memcpy(&cur_ado, abuf, 4);
                        }
                        memset(&ports[count], 0, sizeof(DockPort));
                        ports[count].conn = conn;
                        ports[count].chip_addr = addr;
                        ports[count].route_string = route;
                        ports[count].pid = pid;
                        ports[count].prev_ado = cur_ado;
                        ports[count].initialized = true;
                        wd_fsm_init(&ports[count].fsm);
                        poll_port_telemetry(&ports[count]);
                        log_msg("Attached Dell dock HPM: Route=0x%llx Addr=%llu PID=0x%04x initial reg 0x75=0x%08x",
                                route, addr, pid, cur_ado);
                        count++;
                        added_for_svc++;
                    }
                }
                if (aprop) CFRelease(aprop);
                IOObjectRelease(child);
            }
            IOObjectRelease(children);
        }

        if (added_for_svc == 0) {
            IOServiceClose(conn);
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(it);
    return count;
}

static void dispatch_gesture(DaemonState *st, DockPort *p, WdGestureResult g, bool test_mode) {
    if (g.type == WD_GESTURE_NONE) return;

    const char *gesture_name = "short";
    WdAction act = WD_ACTION_NONE;
    const char *shortcut = NULL;
    const char *cmd = NULL;

    if (g.type == WD_GESTURE_SHORT) {
        bool awake = displays_are_awake(true);
        if (awake) {
            gesture_name = "short_awake";
            act = st->cfg.short_press_awake;
            shortcut = st->cfg.shortcut_short_awake;
            cmd = st->cfg.cmd_short_awake;
        } else {
            gesture_name = "short_asleep";
            act = st->cfg.short_press_asleep;
            shortcut = st->cfg.shortcut_short_asleep;
            cmd = st->cfg.cmd_short_asleep;
        }
    } else if (g.type == WD_GESTURE_DOUBLE) {
        gesture_name = "double";
        act = st->cfg.double_press_action;
        shortcut = st->cfg.shortcut_double;
        cmd = st->cfg.cmd_double;
    } else if (g.type == WD_GESTURE_LONG) {
        gesture_name = "long";
        act = st->cfg.long_press_action;
        shortcut = st->cfg.shortcut_long;
        cmd = st->cfg.cmd_long;
    }

    const char *act_str = test_mode ? "test_mode" : (!st->cfg.enabled ? "disabled" : wd_action_to_string(act));
    log_msg("GESTURE: %s (held %lld ms) -> %s", gesture_name, (long long)g.held_ms, act_str);

    char detail[160];
    snprintf(detail, sizeof(detail), "%s -> %s", gesture_name, act_str);
    record_event(st, "gesture", detail, g.held_ms);

    char msg[512];
    snprintf(msg, sizeof(msg),
             "{\"type\":\"gesture\",\"gesture\":\"%s\",\"action\":\"%s\",\"held_ms\":%lld,\"test_mode\":%s,\"ts\":%.3f}",
             gesture_name, act_str, (long long)g.held_ms, test_mode ? "true" : "false", wall_ts());
    wd_ipc_broadcast(&st->ipc, msg);

    if (!test_mode && st->cfg.enabled && act != WD_ACTION_NONE && act != WD_ACTION_TEST_ONLY) {
        execute_action(st, act, shortcut, cmd);
        wd_fsm_mark_action_fired(&p->fsm, now_ms());
    }
}

static void apply_cli_action(WdButtonConfig *cfg, const char *mode) {
    wd_config_defaults(cfg);
    if (strcmp(mode, "smart") == 0) {
        cfg->short_press_awake = WD_ACTION_LOCK_AND_DISPLAY_SLEEP;
        cfg->short_press_asleep = WD_ACTION_WAKE_DISPLAYS;
        cfg->long_press_enabled = true;
        cfg->long_press_action = WD_ACTION_SYSTEM_SLEEP;
    } else if (strcmp(mode, "sleep") == 0) {
        cfg->short_press_awake = WD_ACTION_SYSTEM_SLEEP;
        cfg->short_press_asleep = WD_ACTION_WAKE_DISPLAYS;
        cfg->long_press_enabled = false;
    } else if (strcmp(mode, "lock") == 0) {
        cfg->short_press_awake = WD_ACTION_LOCK_SCREEN;
        cfg->short_press_asleep = WD_ACTION_WAKE_DISPLAYS;
        cfg->long_press_enabled = false;
    } else if (strcmp(mode, "display") == 0) {
        cfg->short_press_awake = WD_ACTION_DISPLAY_SLEEP;
        cfg->short_press_asleep = WD_ACTION_WAKE_DISPLAYS;
        cfg->long_press_enabled = false;
    }
}

static void usage(const char *prog) {
    fprintf(stderr,
            "Usage: %s [--config <path>] [--socket <path>] [--action smart|sleep|lock|display] [--test]\n"
            "  --config <path>   Load hot-reloadable JSON config (default: %s)\n"
            "  --socket <path>   Unix socket for Control Center IPC (default: %s)\n"
            "  --action <mode>   Legacy CLI preset override (smart|sleep|lock|display)\n"
            "  --test            Log button events without triggering power actions\n",
            prog, WD_DEFAULT_CONFIG_PATH, WD_DEFAULT_SOCKET_PATH);
}

int main(int argc, char **argv) {
    char exe_raw[PATH_MAX];
    uint32_t exe_sz = sizeof(exe_raw);
    if (_NSGetExecutablePath(exe_raw, &exe_sz) == 0) {
        char exe_real[PATH_MAX];
        if (realpath(exe_raw, exe_real) != NULL) {
            strncpy(g_self_path, exe_real, sizeof(g_self_path) - 1);
            g_self_path[sizeof(g_self_path) - 1] = '\0';
        }
    }

    DaemonState st;
    memset(&st, 0, sizeof(st));
    wd_config_defaults(&st.cfg);
    strncpy(st.config_path, WD_DEFAULT_CONFIG_PATH, sizeof(st.config_path) - 1);
    char socket_path[256] = WD_DEFAULT_SOCKET_PATH;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--lock-screen") == 0 && i + 1 < argc) {
            return do_lock_screen_direct((uid_t)strtoul(argv[++i], NULL, 10));
        } else if (strcmp(argv[i], "--check-display") == 0 && i + 1 < argc) {
            return do_check_display_direct((uid_t)strtoul(argv[++i], NULL, 10));
        } else if (strcmp(argv[i], "--toggle-mute") == 0 && i + 1 < argc) {
            return do_toggle_mute_direct((uid_t)strtoul(argv[++i], NULL, 10));
        } else if (strcmp(argv[i], "--run-shortcut") == 0 && i + 2 < argc) {
            uid_t uid = (uid_t)strtoul(argv[++i], NULL, 10);
            return do_run_shortcut_direct(uid, argv[++i]);
        } else if (strcmp(argv[i], "--run-shell") == 0 && i + 2 < argc) {
            uid_t uid = (uid_t)strtoul(argv[++i], NULL, 10);
            return do_run_shell_direct(uid, argv[++i]);
        } else if (strcmp(argv[i], "--test") == 0) {
            st.cli_test_mode = true;
        } else if (strcmp(argv[i], "--config") == 0 && i + 1 < argc) {
            strncpy(st.config_path, argv[++i], sizeof(st.config_path) - 1);
        } else if (strcmp(argv[i], "--socket") == 0 && i + 1 < argc) {
            strncpy(socket_path, argv[++i], sizeof(socket_path) - 1);
        } else if (strcmp(argv[i], "--action") == 0 && i + 1 < argc) {
            const char *mode = argv[++i];
            if (strcmp(mode, "smart") == 0 || strcmp(mode, "sleep") == 0 ||
                strcmp(mode, "lock") == 0 || strcmp(mode, "display") == 0) {
                apply_cli_action(&st.cfg, mode);
                st.has_cli_override = true;
            } else {
                usage(argv[0]);
                return 2;
            }
        } else if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
            usage(argv[0]);
            return 0;
        } else {
            usage(argv[0]);
            return 2;
        }
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
    signal(SIGHUP, on_signal);
    signal(SIGPIPE, SIG_IGN);

    st.start_ms = now_ms();
    reload_config_if_needed(&st, true);

    if (!wd_ipc_init(&st.ipc, socket_path)) {
        log_msg("WARNING: Failed to bind IPC socket %s (%s) — continuing without IPC",
                socket_path, strerror(errno));
    } else {
        log_msg("IPC socket ready at %s", socket_path);
    }

    log_msg("wd19tb-powerbutton v2 starting (pid=%d, uid=%u, config=%s)",
            getpid(), (unsigned)getuid(), st.has_cli_override ? "<cli-override>" : st.config_path);

    bool warned_perm = false;
    bool waiting_logged = false;
    int64_t last_telem_ms = 0;
    int64_t last_cfg_check_ms = 0;
    int64_t last_reconnect_ms = 0;

    while (g_running) {
        int64_t t = now_ms();
        reap_async_children(&st);

        if (g_reload_flag) {
            g_reload_flag = 0;
            reload_config_if_needed(&st, true);
        } else if (t - last_cfg_check_ms >= 500) {
            last_cfg_check_ms = t;
            reload_config_if_needed(&st, false);
        }

        if (st.port_count == 0) {
            if (t - last_reconnect_ms >= RECONNECT_INTERVAL_MS || last_reconnect_ms == 0) {
                last_reconnect_ms = t;
                bool perm_err = false;
                st.port_count = discover_dock_ports(st.ports, MAX_PORTS, &perm_err);
                if (st.port_count == 0) {
                    if (perm_err && !warned_perm) {
                        log_msg("ERROR: Cannot open AppleHPMUserClient (requires root / sudo).");
                        warned_perm = true;
                        if (st.cli_test_mode) {
                            wd_ipc_close(&st.ipc);
                            return 1;
                        }
                    } else if (!perm_err && !waiting_logged) {
                        log_msg("Waiting for Dell WD19TB Thunderbolt dock...");
                        waiting_logged = true;
                    }
                } else {
                    waiting_logged = false;
                    warned_perm = false;
                    last_telem_ms = t;
                    record_event(&st, "dock", "Dell WD19TB dock connected", 0);
                    char evmsg[256];
                    snprintf(evmsg, sizeof(evmsg), "{\"type\":\"dock\",\"event\":\"connected\",\"ts\":%.3f}", wall_ts());
                    wd_ipc_broadcast(&st.ipc, evmsg);
                    broadcast_snapshot(&st);
                }
            }
            wd_ipc_poll(&st.ipc, 100, on_ipc_cmd, on_ipc_connect, on_ipc_disconnect, &st);
            continue;
        }

        bool need_reconnect = false;
        bool test_mode = st.cli_test_mode || wd_ipc_any_test_mode(&st.ipc);

        for (int i = 0; i < st.port_count; i++) {
            DockPort *p = &st.ports[i];
            uint8_t buf[64] = {0};
            uint64_t rlen = 0;
            kern_return_t kr = iecs_read(p->conn, p->chip_addr, REG_TX_ALERT, buf, sizeof(buf), &rlen);
            if (kr != KERN_SUCCESS || rlen < 4) {
                log_msg("Dock read failed (Route=0x%llx Addr=%llu kr=0x%x rlen=%llu) — will reconnect",
                        p->route_string, p->chip_addr, kr, rlen);
                need_reconnect = true;
                break;
            }

            uint32_t ado = 0;
            memcpy(&ado, buf, 4);

            if (ado != p->prev_ado) {
                log_msg("Reg 0x75 changed (Route=0x%llx Addr=%llu): 0x%08x -> 0x%08x",
                        p->route_string, p->chip_addr, p->prev_ado, ado);

                if (ado == ADO_POWER_BTN_PRESS) {
                    wd_fsm_on_down(&p->fsm, &st.cfg, t);
                    record_event(&st, "button_down", "Power button pressed", 0);
                    char bmsg[256];
                    snprintf(bmsg, sizeof(bmsg),
                             "{\"type\":\"button\",\"event\":\"down\",\"reg75\":\"0x%08x\",\"ts\":%.3f}",
                             ado, wall_ts());
                    wd_ipc_broadcast(&st.ipc, bmsg);
                } else if (ado == ADO_POWER_BTN_RELEASE && p->fsm.pressed) {
                    int64_t held = t - p->fsm.press_ms;
                    if (held < 0) held = 0;
                    record_event(&st, "button_up", "Power button released", held);
                    char bmsg[256];
                    snprintf(bmsg, sizeof(bmsg),
                             "{\"type\":\"button\",\"event\":\"up\",\"held_ms\":%lld,\"reg75\":\"0x%08x\",\"ts\":%.3f}",
                             (long long)held, ado, wall_ts());
                    wd_ipc_broadcast(&st.ipc, bmsg);

                    WdGestureResult g = wd_fsm_on_up(&p->fsm, &st.cfg, t, test_mode);
                    dispatch_gesture(&st, p, g, test_mode);
                }
                p->prev_ado = ado;
            } else {
                WdGestureResult g = wd_fsm_tick(&p->fsm, &st.cfg, t, test_mode);
                dispatch_gesture(&st, p, g, test_mode);
            }
        }

        if (need_reconnect) {
            close_ports(st.ports, &st.port_count);
            last_reconnect_ms = t;
            record_event(&st, "dock", "Dell WD19TB dock disconnected", 0);
            char evmsg[256];
            snprintf(evmsg, sizeof(evmsg), "{\"type\":\"dock\",\"event\":\"disconnected\",\"ts\":%.3f}", wall_ts());
            wd_ipc_broadcast(&st.ipc, evmsg);
            broadcast_snapshot(&st);
            wd_ipc_poll(&st.ipc, 100, on_ipc_cmd, on_ipc_connect, on_ipc_disconnect, &st);
            continue;
        }

        if (t - last_telem_ms >= TELEMETRY_INTERVAL_MS && wd_ipc_client_count(&st.ipc) > 0) {
            last_telem_ms = t;
            for (int i = 0; i < st.port_count; i++) {
                poll_port_telemetry(&st.ports[i]);
            }
            broadcast_snapshot(&st);
        }

        wd_ipc_poll(&st.ipc, POLL_INTERVAL_MS, on_ipc_cmd, on_ipc_connect, on_ipc_disconnect, &st);
    }

    set_caffeine(&st, false);
    close_ports(st.ports, &st.port_count);
    wd_ipc_close(&st.ipc);
    if (g_read_buf) {
        vm_deallocate(mach_task_self(), g_read_buf, 64);
    }
    log_msg("wd19tb-powerbutton v2 stopped.");
    return 0;
}
