CC = clang
CFLAGS = -O2 -Wall -Wextra -Werror
DAEMON_LDFLAGS = -pthread -framework IOKit -framework CoreFoundation -framework CoreGraphics -framework CoreAudio

.PHONY: all daemon app test clean

all: daemon app

daemon: daemon/wd19tb-powerbutton

daemon/wd19tb-powerbutton: daemon/wd19tb-powerbutton.c daemon/wd19tb_config.c daemon/wd19tb_config.h daemon/wd19tb_hpm_policy.c daemon/wd19tb_hpm_policy.h daemon/wd19tb_ipc.c daemon/wd19tb_ipc.h
	$(CC) $(CFLAGS) -o $@ daemon/wd19tb-powerbutton.c daemon/wd19tb_config.c daemon/wd19tb_hpm_policy.c daemon/wd19tb_ipc.c $(DAEMON_LDFLAGS)

daemon/test_config_fsm: daemon/test_config_fsm.c daemon/wd19tb_config.c daemon/wd19tb_config.h daemon/wd19tb_hpm_policy.c daemon/wd19tb_hpm_policy.h
	$(CC) $(CFLAGS) -o $@ daemon/test_config_fsm.c daemon/wd19tb_config.c daemon/wd19tb_hpm_policy.c

app:
	./scripts/build-app.sh

test: daemon/test_config_fsm daemon/wd19tb-powerbutton
	./daemon/test_config_fsm
	cd app && swift test

clean:
	rm -f daemon/wd19tb-powerbutton daemon/test_config_fsm
	rm -rf build
	cd app && swift package clean
