#include "wd19tb_ipc.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static void set_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }
#ifdef SO_NOSIGPIPE
    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
}

bool wd_ipc_init(WdIpcServer *srv, const char *socket_path) {
    memset(srv, 0, sizeof(*srv));
    srv->listen_fd = -1;
    srv->wake_fd = -1;
    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        srv->clients[i].fd = -1;
    }
    if (!socket_path || !*socket_path) return false;

    strncpy(srv->socket_path, socket_path, sizeof(srv->socket_path) - 1);
    unlink(socket_path);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return false;
    set_nonblock(fd);

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    if (strlen(socket_path) >= sizeof(addr.sun_path)) {
        close(fd);
        return false;
    }
    strncpy(addr.sun_path, socket_path, sizeof(addr.sun_path) - 1);

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        close(fd);
        return false;
    }
    /* Allow unprivileged GUI app to connect for telemetry & safe reload/test_mode commands */
    (void)chmod(socket_path, 0666);

    if (listen(fd, 8) < 0) {
        close(fd);
        unlink(socket_path);
        return false;
    }

    srv->listen_fd = fd;
    return true;
}

void wd_ipc_set_wake_fd(WdIpcServer *srv, int wake_fd) {
    if (!srv) return;
    srv->wake_fd = wake_fd;
}

static void drop_client(WdIpcServer *srv, int idx) {
    if (idx < 0 || idx >= WD_IPC_MAX_CLIENTS) return;
    if (srv->clients[idx].fd >= 0) {
        close(srv->clients[idx].fd);
    }
    srv->clients[idx].fd = -1;
    srv->clients[idx].wants_test_mode = false;
    srv->clients[idx].rx_len = 0;
}

void wd_ipc_close(WdIpcServer *srv) {
    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        drop_client(srv, i);
    }
    if (srv->listen_fd >= 0) {
        close(srv->listen_fd);
        srv->listen_fd = -1;
    }
    if (srv->socket_path[0] != '\0') {
        unlink(srv->socket_path);
    }
}

void wd_ipc_send_client(WdIpcServer *srv, int client_idx, const char *json_line) {
    if (client_idx < 0 || client_idx >= WD_IPC_MAX_CLIENTS) return;
    int fd = srv->clients[client_idx].fd;
    if (fd < 0 || !json_line) return;

    size_t len = strlen(json_line);
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = send(fd, json_line + sent, len - sent, MSG_DONTWAIT);
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) return;
            drop_client(srv, client_idx);
            return;
        }
        sent += (size_t)n;
    }
    char nl = '\n';
    (void)send(fd, &nl, 1, MSG_DONTWAIT);
}

void wd_ipc_broadcast(WdIpcServer *srv, const char *json_line) {
    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        if (srv->clients[i].fd >= 0) {
            wd_ipc_send_client(srv, i, json_line);
        }
    }
}

bool wd_ipc_any_test_mode(const WdIpcServer *srv) {
    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        if (srv->clients[i].fd >= 0 && srv->clients[i].wants_test_mode) {
            return true;
        }
    }
    return false;
}

int wd_ipc_client_count(const WdIpcServer *srv) {
    int c = 0;
    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        if (srv->clients[i].fd >= 0) c++;
    }
    return c;
}

void wd_ipc_poll(WdIpcServer *srv, int timeout_ms, WdIpcCmdCallback on_cmd,
                 void (*on_connect)(WdIpcServer *srv, int client_idx, void *ctx),
                 void (*on_disconnect)(WdIpcServer *srv, void *ctx),
                 void *ctx) {
    if (srv->listen_fd < 0 && srv->wake_fd < 0) {
        if (timeout_ms > 0) usleep((useconds_t)timeout_ms * 1000u);
        return;
    }

    struct pollfd pfds[2 + WD_IPC_MAX_CLIENTS];
    int slot_map[2 + WD_IPC_MAX_CLIENTS];
    int nfds = 0;

    if (srv->wake_fd >= 0) {
        pfds[nfds].fd = srv->wake_fd;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        slot_map[nfds] = -2;
        nfds++;
    }

    if (srv->listen_fd >= 0) {
        pfds[nfds].fd = srv->listen_fd;
        pfds[nfds].events = POLLIN;
        pfds[nfds].revents = 0;
        slot_map[nfds] = -1;
        nfds++;
    }

    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
        if (srv->clients[i].fd >= 0) {
            pfds[nfds].fd = srv->clients[i].fd;
            pfds[nfds].events = POLLIN;
            pfds[nfds].revents = 0;
            slot_map[nfds] = i;
            nfds++;
        }
    }

    int ready = poll(pfds, (nfds_t)nfds, timeout_ms);
    if (ready <= 0) return;

    for (int p = 0; p < nfds; p++) {
        int idx = slot_map[p];

        /* Drain self-pipe wakeup notifications */
        if (idx == -2) {
            if (pfds[p].revents & POLLIN) {
                char drain[64];
                while (read(srv->wake_fd, drain, sizeof(drain)) > 0) {
                }
            }
            continue;
        }

        /* Accept new connections */
        if (idx == -1) {
            if (pfds[p].revents & POLLIN) {
                while (1) {
                    int cfd = accept(srv->listen_fd, NULL, NULL);
                    if (cfd < 0) break;
                    set_nonblock(cfd);
                    int slot = -1;
                    for (int i = 0; i < WD_IPC_MAX_CLIENTS; i++) {
                        if (srv->clients[i].fd < 0) {
                            slot = i;
                            break;
                        }
                    }
                    if (slot < 0) {
                        close(cfd);
                    } else {
                        srv->clients[slot].fd = cfd;
                        srv->clients[slot].wants_test_mode = false;
                        srv->clients[slot].rx_len = 0;
                        if (on_connect) on_connect(srv, slot, ctx);
                    }
                }
            }
            continue;
        }

        /* Handle client messages & disconnects */
        if (idx < 0 || srv->clients[idx].fd < 0) continue;

        if (pfds[p].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            drop_client(srv, idx);
            if (on_disconnect) on_disconnect(srv, ctx);
            continue;
        }
        if (!(pfds[p].revents & POLLIN)) continue;

        WdIpcClient *cl = &srv->clients[idx];
        char tmp[512];
        ssize_t n = recv(cl->fd, tmp, sizeof(tmp), 0);
        if (n <= 0) {
            if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
            drop_client(srv, idx);
            if (on_disconnect) on_disconnect(srv, ctx);
            continue;
        }

        for (ssize_t k = 0; k < n; k++) {
            char ch = tmp[k];
            if (ch == '\n') {
                cl->rx_buf[cl->rx_len] = '\0';
                if (cl->rx_len > 0 && on_cmd) {
                    on_cmd(srv, idx, cl->rx_buf, ctx);
                }
                cl->rx_len = 0;
            } else if (ch != '\r') {
                if (cl->rx_len + 1 < sizeof(cl->rx_buf)) {
                    cl->rx_buf[cl->rx_len++] = ch;
                }
            }
        }
    }
}

size_t wd_json_escape(const char *src, char *dst, size_t dst_sz) {
    if (!dst || dst_sz == 0) return 0;
    size_t out = 0;
    if (!src) {
        dst[0] = '\0';
        return 0;
    }
    for (const unsigned char *p = (const unsigned char *)src; *p; p++) {
        const char *rep = NULL;
        char ubuf[8];
        if (*p == '"') rep = "\\\"";
        else if (*p == '\\') rep = "\\\\";
        else if (*p == '\n') rep = "\\n";
        else if (*p == '\r') rep = "\\r";
        else if (*p == '\t') rep = "\\t";
        else if (*p < 0x20) {
            snprintf(ubuf, sizeof(ubuf), "\\u%04x", (unsigned)*p);
            rep = ubuf;
        }
        if (rep) {
            size_t rl = strlen(rep);
            if (out + rl >= dst_sz) break;
            memcpy(dst + out, rep, rl);
            out += rl;
        } else {
            if (out + 1 >= dst_sz) break;
            dst[out++] = (char)*p;
        }
    }
    dst[out] = '\0';
    return out;
}
