#ifndef CDDC_BRIDGE_H
#define CDDC_BRIDGE_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>

typedef void *WDAVHandle;

/* Dynamically resolves Apple Silicon IOAVService symbols from IOKit.framework */
bool wd_ddc_supported(void);
WDAVHandle wd_avservice_create(io_service_t service);
void wd_avservice_release(WDAVHandle av);
IOReturn wd_avservice_write_i2c(WDAVHandle av, uint32_t chip_addr, uint32_t data_addr,
                                const uint8_t *buf, uint32_t len);
IOReturn wd_avservice_read_i2c(WDAVHandle av, uint32_t chip_addr, uint32_t data_addr,
                               uint8_t *buf, uint32_t len);

/* Queries BSD Ethernet link speed/duplex & active carrier via SIOCGIFMEDIA */
typedef struct {
    bool link_active;
    int speed_mbps;
    bool full_duplex;
    char media_description[64];
} WDEthernetMediaInfo;

bool wd_eth_get_media(const char *ifname, WDEthernetMediaInfo *out_info);

/* Queries BSD interface byte counters & IPv4/IPv6/MAC via getifaddrs */
typedef struct {
    bool found;
    bool is_up;
    bool is_running;
    uint64_t rx_bytes;
    uint64_t tx_bytes;
    char ipv4[64];
    char ipv6[128];
    char mac[32];
} WDEthernetStats;

bool wd_eth_get_stats(const char *ifname, WDEthernetStats *out_stats);

/* Real-time unprivileged AppleSMC power sensor readout (sub-second updates) */
typedef struct {
    bool valid;
    double dc_in_watts;      /* PDTR */
    double dc_in_volts;      /* VD0R */
    double dc_in_amps;       /* ID0R */
    double system_watts;     /* PSTR */
    double battery_watts;    /* PPBR */
} WDSMCPowerInfo;

bool wd_smc_read_power(WDSMCPowerInfo *out_info);

#endif /* CDDC_BRIDGE_H */
