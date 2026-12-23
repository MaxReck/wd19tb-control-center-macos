#include "cddc_bridge.h"

#include <arpa/inet.h>
#include <dlfcn.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_media.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

typedef CFTypeRef (*IOAVServiceCreateWithService_t)(CFAllocatorRef, io_service_t);
typedef IOReturn (*IOAVServiceWriteI2C_t)(CFTypeRef, uint32_t, uint32_t, const void *, uint32_t);
typedef IOReturn (*IOAVServiceReadI2C_t)(CFTypeRef, uint32_t, uint32_t, void *, uint32_t);

static IOAVServiceCreateWithService_t fn_create = NULL;
static IOAVServiceWriteI2C_t fn_write = NULL;
static IOAVServiceReadI2C_t fn_read = NULL;
static bool g_resolved = false;

static void resolve_av_symbols(void) {
    if (g_resolved) return;
    g_resolved = true;
    void *lib = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!lib) return;
    fn_create = (IOAVServiceCreateWithService_t)dlsym(lib, "IOAVServiceCreateWithService");
    fn_write = (IOAVServiceWriteI2C_t)dlsym(lib, "IOAVServiceWriteI2C");
    fn_read = (IOAVServiceReadI2C_t)dlsym(lib, "IOAVServiceReadI2C");
}

bool wd_ddc_supported(void) {
    resolve_av_symbols();
    return fn_create != NULL && fn_write != NULL && fn_read != NULL;
}

WDAVHandle wd_avservice_create(io_service_t service) {
    resolve_av_symbols();
    if (!fn_create) return NULL;
    return (WDAVHandle)fn_create(kCFAllocatorDefault, service);
}

void wd_avservice_release(WDAVHandle av) {
    if (av) CFRelease((CFTypeRef)av);
}

IOReturn wd_avservice_write_i2c(WDAVHandle av, uint32_t chip_addr, uint32_t data_addr,
                                const uint8_t *buf, uint32_t len) {
    resolve_av_symbols();
    if (!fn_write || !av) return kIOReturnUnsupported;
    return fn_write((CFTypeRef)av, chip_addr, data_addr, buf, len);
}

IOReturn wd_avservice_read_i2c(WDAVHandle av, uint32_t chip_addr, uint32_t data_addr,
                               uint8_t *buf, uint32_t len) {
    resolve_av_symbols();
    if (!fn_read || !av) return kIOReturnUnsupported;
    return fn_read((CFTypeRef)av, chip_addr, data_addr, buf, len);
}

bool wd_eth_get_media(const char *ifname, WDEthernetMediaInfo *out_info) {
    if (!ifname || !out_info) return false;
    memset(out_info, 0, sizeof(*out_info));
    snprintf(out_info->media_description, sizeof(out_info->media_description), "No carrier");

    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return false;

    struct ifmediareq ifmr;
    memset(&ifmr, 0, sizeof(ifmr));
    strncpy(ifmr.ifm_name, ifname, sizeof(ifmr.ifm_name) - 1);

    if (ioctl(fd, SIOCGIFMEDIA, &ifmr) < 0) {
        close(fd);
        return false;
    }
    close(fd);

    out_info->link_active = ((ifmr.ifm_status & IFM_AVALID) != 0) && ((ifmr.ifm_status & IFM_ACTIVE) != 0);
    if (!out_info->link_active) {
        snprintf(out_info->media_description, sizeof(out_info->media_description), "No cable");
        return true;
    }

    int sub = IFM_SUBTYPE(ifmr.ifm_active);
    out_info->full_duplex = (ifmr.ifm_active & IFM_FDX) != 0;
    switch (sub) {
    case IFM_10_T:
        out_info->speed_mbps = 10;
        break;
    case IFM_100_TX:
        out_info->speed_mbps = 100;
        break;
    case IFM_1000_T:
    case IFM_1000_SX:
    case IFM_1000_LX:
    case IFM_1000_CX:
        out_info->speed_mbps = 1000;
        break;
#ifdef IFM_2500_T
    case IFM_2500_T:
        out_info->speed_mbps = 2500;
        break;
#endif
    default:
        out_info->speed_mbps = 0;
        break;
    }

    if (out_info->speed_mbps > 0) {
        snprintf(out_info->media_description, sizeof(out_info->media_description),
                 "%d Mbps %s", out_info->speed_mbps,
                 out_info->full_duplex ? "Full Duplex" : "Half Duplex");
    } else {
        snprintf(out_info->media_description, sizeof(out_info->media_description), "Active");
    }
    return true;
}

bool wd_eth_get_stats(const char *ifname, WDEthernetStats *out_stats) {
    if (!ifname || !out_stats) return false;
    memset(out_stats, 0, sizeof(*out_stats));

    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) != 0 || !ifap) return false;

    for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_name || strcmp(ifa->ifa_name, ifname) != 0) continue;
        out_stats->found = true;
        out_stats->is_up = (ifa->ifa_flags & IFF_UP) != 0;
        out_stats->is_running = (ifa->ifa_flags & IFF_RUNNING) != 0;

        if (!ifa->ifa_addr) continue;
        sa_family_t fam = ifa->ifa_addr->sa_family;
        if (fam == AF_LINK) {
            const struct sockaddr_dl *sdl = (const struct sockaddr_dl *)ifa->ifa_addr;
            if (sdl->sdl_alen == 6) {
                const unsigned char *m = (const unsigned char *)LLADDR(sdl);
                snprintf(out_stats->mac, sizeof(out_stats->mac),
                         "%02x:%02x:%02x:%02x:%02x:%02x",
                         m[0], m[1], m[2], m[3], m[4], m[5]);
            }
            if (ifa->ifa_data) {
                const struct if_data *d = (const struct if_data *)ifa->ifa_data;
                out_stats->rx_bytes = d->ifi_ibytes;
                out_stats->tx_bytes = d->ifi_obytes;
            }
        } else if (fam == AF_INET && out_stats->ipv4[0] == '\0') {
            const struct sockaddr_in *sin = (const struct sockaddr_in *)ifa->ifa_addr;
            inet_ntop(AF_INET, &sin->sin_addr, out_stats->ipv4, sizeof(out_stats->ipv4));
        } else if (fam == AF_INET6 && out_stats->ipv6[0] == '\0') {
            const struct sockaddr_in6 *sin6 = (const struct sockaddr_in6 *)ifa->ifa_addr;
            inet_ntop(AF_INET6, &sin6->sin6_addr, out_stats->ipv6, sizeof(out_stats->ipv6));
        }
    }

    freeifaddrs(ifap);
    return out_stats->found;
}

/* ---- Unprivileged Read-Only AppleSMC Real-Time Power Sensors ---- */

typedef struct {
    uint32_t key;
    uint8_t vers[6];
    uint8_t pLimitData[16];
    uint32_t keyInfo_size;
    uint32_t keyInfo_type;
    uint8_t keyInfo_attr;
    uint8_t padding[3];
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} WDSMCKeyData;

static uint32_t smc_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           ((uint32_t)(uint8_t)s[3]);
}

static bool smc_read_float(io_connect_t conn, const char *key, double *out_val) {
    WDSMCKeyData inp, out;
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));
    inp.key = smc_fourcc(key);
    inp.data8 = 9; /* kSMCGetKeyInfo */
    size_t out_sz = sizeof(out);
    if (IOConnectCallStructMethod(conn, 2, &inp, sizeof(inp), &out, &out_sz) != KERN_SUCCESS || out.result != 0) {
        return false;
    }
    uint32_t sz = out.keyInfo_size;
    uint32_t typ = out.keyInfo_type;
    if (sz != 4 || typ != smc_fourcc("flt ")) {
        return false;
    }
    memset(&inp, 0, sizeof(inp));
    memset(&out, 0, sizeof(out));
    inp.key = smc_fourcc(key);
    inp.keyInfo_size = sz;
    inp.data8 = 5; /* kSMCReadKey */
    out_sz = sizeof(out);
    if (IOConnectCallStructMethod(conn, 2, &inp, sizeof(inp), &out, &out_sz) != KERN_SUCCESS || out.result != 0) {
        return false;
    }
    float f = 0.0f;
    memcpy(&f, out.bytes, sizeof(float));
    *out_val = (double)f;
    return true;
}

bool wd_smc_read_power(WDSMCPowerInfo *out_info) {
    if (!out_info) return false;
    memset(out_info, 0, sizeof(*out_info));

    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (svc == IO_OBJECT_NULL) return false;

    io_connect_t conn = IO_OBJECT_NULL;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr != KERN_SUCCESS || conn == IO_OBJECT_NULL) return false;

    double v = 0;
    bool any = false;
    if (smc_read_float(conn, "PDTR", &v)) { out_info->dc_in_watts = v; any = true; }
    if (smc_read_float(conn, "VD0R", &v)) { out_info->dc_in_volts = v; any = true; }
    if (smc_read_float(conn, "ID0R", &v)) { out_info->dc_in_amps = v; any = true; }
    if (smc_read_float(conn, "PSTR", &v)) { out_info->system_watts = v; any = true; }
    if (smc_read_float(conn, "PPBR", &v)) { out_info->battery_watts = v; }

    IOServiceClose(conn);
    out_info->valid = any;
    return any;
}
