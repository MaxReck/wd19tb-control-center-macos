#ifndef WD19TB_IPC_H
#define WD19TB_IPC_H

#include <stdbool.h>
#include <stddef.h>

#define WD_IPC_MAX_CLIENTS 8
#define WD_IPC_LINE_MAX    1024

typedef struct {
    int fd;
    bool wants_test_mode;
    char rx_buf[WD_IPC_LINE_MAX];
    size_t rx_len;
} WdIpcClient;

typedef struct {
    int listen_fd;
    int wake_fd;
    char socket_path[256];
    WdIpcClient clients[WD_IPC_MAX_CLIENTS];
} WdIpcServer;

typedef void (*WdIpcCmdCallback)(WdIpcServer *srv, int client_idx, const char *line, void *ctx);

bool wd_ipc_init(WdIpcServer *srv, const char *socket_path);
void wd_ipc_set_wake_fd(WdIpcServer *srv, int wake_fd);
void wd_ipc_close(WdIpcServer *srv);

/* Polls listen + client sockets up to timeout_ms; returns true if any client connected/sent data */
void wd_ipc_poll(WdIpcServer *srv, int timeout_ms, WdIpcCmdCallback on_cmd,
                 void (*on_connect)(WdIpcServer *srv, int client_idx, void *ctx),
                 void (*on_disconnect)(WdIpcServer *srv, void *ctx),
                 void *ctx);

void wd_ipc_send_client(WdIpcServer *srv, int client_idx, const char *json_line);
void wd_ipc_broadcast(WdIpcServer *srv, const char *json_line);
bool wd_ipc_any_test_mode(const WdIpcServer *srv);
int wd_ipc_client_count(const WdIpcServer *srv);

/* Escapes raw string into JSON-safe content (without surrounding quotes) */
size_t wd_json_escape(const char *src, char *dst, size_t dst_sz);

#endif /* WD19TB_IPC_H */
