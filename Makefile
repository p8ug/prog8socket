#
# Simple Makefile for a Prog8 program.
#

# Cross-platform removal command
ifeq ($(OS),Windows_NT)
    CLEAN = del /Q build\* 
    CP = copy
    RM = del /Q
    MD = mkdir
else
    CLEAN = rm -f build/*
    CP = cp -p
    RM = rm -fr
    MD = mkdir -p
endif

# disk image settings
DISKTYPE=d71
DISKNAME=u2plus
DISK=build/$(DISKNAME).$(DISKTYPE)

# Emulator settings
EMU_CMD=x64sc
EMU_CMD128=x128
EMU_BASE=-default -keymap 1 -model ntsc
EMU_DISK08=-8 $(DISK) -drive8type 1571
EMU_DISK10=-fs10 build -devicebackend10 1 -busdevice10 -trapdevice10
EMU_DISK=$(EMU_DISK08) $(EMU_DISK10)
#EMU_KERNAL=-kernal jiffykernal
#EMU_REUSIZE=2048
EMU_REUSIZE=256
#EMU_REU=-reu -reusize $(EMU_REUSIZE) -reuimage build/reu-image.bin -reuimagerw
EMU_REU=-reu -reusize $(EMU_REUSIZE)
EMU=$(EMU_CMD) $(EMU_BASE) $(EMU_KERNAL) $(EMU_DISK) $(EMU_REU)
EMU128=$(EMU_CMD128) $(EMU_BASE) $(EMU_KERNAL) $(EMU_DISK) $(EMU_REU)

# compilers: p8c builds, prog8c is used as a second opinion in 'make check'
PCC=p8c
PCCCHECK=prog8c
# the library is in src/, the programs that use it in demo/.
# build/gen holds generated modules (nettest_config.p8) and is searched first
PCCARGSC64=-srcdirs build/gen:demo:demo/c64:src:src/c64 -asmlist -target c64
PCCARGSC128=-srcdirs build/gen:demo:demo/c128:src:src/c128 -asmlist -target c128
PCCARGSCX16=-srcdirs build/gen:demo:demo/cx16:src:src/cx16 -asmlist -target cx16
# the X16 with ZiModem (the serial / WiFi card) in place of the Calypso
PCCARGSCX16ZI=-srcdirs build/gen:demo:demo/cx16zi:demo/cx16:src:src/cx16 -asmlist -target cx16
# the C64 with the WiC64 (user port) in place of the Ultimate's UCI
PCCARGSC64WIC=-srcdirs build/gen:demo:demo/c64wic:demo/c64:src:src/c64 -asmlist -target c64
# the C64 with Meatloaf's network device (IEC 16) in place of the Ultimate's UCI
PCCARGSC64ML=-srcdirs build/gen:demo:demo/c64ml:demo/c64:src:src/c64 -asmlist -target c64
# with demo/c64mld's soak_hook (a drive on the same bus) before demo's
PCCARGSC64MLD=-srcdirs build/gen:demo/c64mld:demo:demo/c64ml:demo/c64:src:src/c64 -asmlist -target c64
# and with demo/c64mld11's soak_drive: the Ultimate's drive 11
PCCARGSC64MLD11=-srcdirs build/gen:demo/c64mld11:demo/c64mld:demo:demo/c64ml:demo/c64:src:src/c64 -asmlist -target c64
# the MEGA65: its Ethernet with mega-ip (ETHML.BIN, built for bank 1, ML only).  build/genm65 holds a
# socket_features.p8 with the static address of M65_ADDRESS
PCCARGSM65=-srcdirs build/genm65:build/gen:demo:demo/mega65:src:src/mega65 -asmlist -target mega65
# the Picocomputer 6502 (RP6502) with Wi-Fi: the RIA W's modems (p8c only)
PCCARGSRP=-srcdirs build/gen:demo:demo/rp6502:src:src/rp6502 -asmlist -target rp6502

# mega-ip's sources (github.com/mega65-c65/mega-ip, with the bank settings
# and ML_ONLY switch of its local branch prog8), for ETHML.BIN
MEGAIP_DIR ?= ../mega-ip
# the MEGA65's address (gateway, DNS server) when the network has no DHCP;
# empty: DHCP
M65_ADDRESS ?=
M65_GATEWAY ?=
M65_DNS ?=
M65FEATURES = build/genm65/socket_features.p8

# address of the host running tools/nettestd.py, built into nettest/main
SERVER ?= $(shell ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || hostname -I 2>/dev/null | cut -d' ' -f1)
PORT ?= 6464
CONFIG	= build/gen/nettest_config.p8

PROGSC64  = build/xmemtestc64.prg build/ovltestc64.prg build/mainc64.prg build/nkc64.prg build/nettestc64.prg build/ntpc64.prg build/netbenchc64.prg build/streamc64.prg build/soakc64.prg build/bigreadc64.prg build/nettestc64wic.prg build/soakc64wic.prg build/nettestc64ml.prg build/soakc64ml.prg build/soakc64mld.prg build/soakc64mld11.prg
PROGSCX16 = build/maincx16.prg build/nkcx16.prg build/nettestcx16.prg build/ntpcx16.prg build/netbenchcx16.prg build/soakcx16.prg build/ziprobecx16.prg build/zibaudcx16.prg build/trailreadcx16.prg build/nettestcx16zi.prg build/soakcx16zi.prg
PROGSM65 = build/nettestm65.prg build/soakm65.prg build/netbenchm65.prg build/streamm65.prg
PROGSRP = build/nettestrp.rp6502 build/mainrp.rp6502 build/soakrp.rp6502 build/netbenchrp.rp6502
PROGS	= $(PROGSC64) $(PROGSCX16) $(PROGSM65) $(PROGSRP) build/NETZI.BIN
LIBSRCS	= src/socket_base.p8 src/socket_loader.p8
LIBSRCS	+= src/socket_features.p8
# every program depends on all library and demo sources, and on the
# target's platform files, so a change to any of them rebuilds it
COMMONSRCS = $(wildcard src/*.p8 demo/*.p8)
SRCSC64	= $(COMMONSRCS) $(wildcard src/c64/*.p8 demo/c64/*.p8) $(CONFIG)
SRCSCX16= $(COMMONSRCS) $(wildcard src/cx16/*.p8 demo/cx16/*.p8) $(CONFIG)
SRCSM65 = $(COMMONSRCS) $(wildcard src/mega65/*.p8 demo/mega65/*.p8) $(CONFIG) $(M65FEATURES)
SRCSRP  = $(COMMONSRCS) $(wildcard src/rp6502/*.p8 demo/rp6502/*.p8) $(CONFIG)

.PHONY: all build check bins check-bins nettest run-nettest run-ml-nettest run-ml-soak run-ml-drive-soak run-ml-drive11-soak run-vice-nettest run-vice-soak run-xemu-nettest run-xemu-soak run-m65-nettest run-m65-soak run-rp6502-nettest run-rp6502-soak run-f256-nettest run-f256flat-nettest run-f256wifi-nettest run-nettestovl run-nettestovl2 run-ovltest run-xmemtest run-xmemtestovl run-bigread run-soak run-ntp run-stream push-to-c64u push-nk-to-c64u FORCE

all: build $(PROGS) disk

build:
	$(MD) build/gen

# rewritten only when SERVER, SERVER_NAME or PORT change
$(CONFIG): FORCE | build
	@printf ';\n; generated by make: SERVER=%s SERVER_NAME=%s PORT=%s\n;\ncfg {\n    str server = "%s"\n    str server_name = "%s"\n    const uword port = %s\n}\n' \
		"$(SERVER)" "$(SERVER_NAME)" "$(PORT)" "$(SERVER)" "$(SERVER_NAME)" "$(PORT)" > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; echo "nettest server: $(SERVER):$(PORT) $(SERVER_NAME)"; fi

build/%c64.prg: demo/%.p8 $(SRCSC64) | build
	$(PCC) $(PCCARGSC64) -o $@ $<

# bigread reads into the driver's buffer too (socket_uci_hw.read_socket()):
# socket_features.p8 with UCI_SMALL_REPLIES off, in build/genbig
BIGFEATURES = build/genbig/socket_features.p8
$(BIGFEATURES): src/socket_features.p8 | build
	@$(MD) build/genbig
	sed 's/const bool UCI_SMALL_REPLIES = true/const bool UCI_SMALL_REPLIES = false/' src/socket_features.p8 > $@
	@grep -q 'UCI_SMALL_REPLIES = false' $@ || { echo "$@: no UCI_SMALL_REPLIES to turn off"; rm $@; exit 1; }

build/bigreadc64.prg: demo/bigread.p8 $(SRCSC64) $(BIGFEATURES) | build
	$(PCC) -srcdirs build/genbig:build/gen:demo:demo/c64:src:src/c64 -asmlist -target c64 -o $@ $<

build/%cx16.prg: demo/%.p8 $(SRCSCX16) | build
	$(PCC) $(PCCARGSCX16) -o $@ $<

build/%cx16zi.prg: demo/%.p8 $(SRCSCX16) $(wildcard demo/cx16zi/*.p8) | build
	$(PCC) $(PCCARGSCX16ZI) -o $@ $<

build/%c64wic.prg: demo/%.p8 $(SRCSC64) $(wildcard demo/c64wic/*.p8) | build
	$(PCC) $(PCCARGSC64WIC) -o $@ $<

build/%c64ml.prg: demo/%.p8 $(SRCSC64) $(wildcard demo/c64ml/*.p8) | build
	$(PCC) $(PCCARGSC64ML) -o $@ $<

build/%c64mld.prg: demo/%.p8 $(SRCSC64) $(wildcard demo/c64ml/*.p8 demo/c64mld/*.p8) | build
	$(PCC) $(PCCARGSC64MLD) -o $@ $<

build/%c64mld11.prg: demo/%.p8 $(SRCSC64) $(wildcard demo/c64ml/*.p8 demo/c64mld/*.p8 demo/c64mld11/*.p8) | build
	$(PCC) $(PCCARGSC64MLD11) -o $@ $<

build/%m65.prg: demo/%.p8 $(SRCSM65) | build
	$(PCC) $(PCCARGSM65) -o $@ $<

build/%rp.rp6502: demo/%.p8 $(SRCSRP) | build
	$(PCC) $(PCCARGSRP) -o $@ $<

# the F256K2 (its W6100, wired Ethernet; p8c only)
build/%f256.pgz: demo/%.p8 $(COMMONSRCS) $(wildcard src/f256/*.p8 demo/f256/*.p8) $(CONFIG) | build
	$(PCC) -srcdirs build/gen:demo:demo/f256:src:src/f256 -asmlist -target f256 -o $@ $<

# the F256K2 with flat memory: the 65816's native mode (target f256flat,
# a 2x core; p8c only)
build/%f256flat.pgz: demo/%.p8 $(COMMONSRCS) $(wildcard src/f256/*.p8 demo/f256/*.p8) $(CONFIG) | build
	$(PCC) -srcdirs build/gen:demo:demo/f256:src:src/f256 -asmlist -target f256flat -o $@ $<

# the F256K2's WizFi360 (Wi-Fi; p8c only)
build/%f256wifi.pgz: demo/%.p8 $(COMMONSRCS) $(wildcard src/f256/*.p8 demo/f256/*.p8 demo/f256wifi/*.p8) $(CONFIG) | build
	$(PCC) -srcdirs build/gen:demo:demo/f256wifi:demo/f256:src:src/f256 -asmlist -target f256 -o $@ $<

# the F256K and Jr. (the MicroKernel's TCP and UDP; p8c only)
build/%f256k.pgz: demo/%.p8 $(COMMONSRCS) $(wildcard src/f256/*.p8 demo/f256/*.p8 demo/f256k/*.p8) $(CONFIG) | build
	$(PCC) -srcdirs build/gen:demo:demo/f256k:demo/f256:src:src/f256 -asmlist -target f256 -o $@ $<

# socket_features.p8 with MEGAIP_ADDRESS, _GATEWAY and _DNS_SERVER from
# M65_ADDRESS, M65_GATEWAY and M65_DNS (dotted); rewritten only when they change
$(M65FEATURES): src/socket_features.p8 FORCE | build
	@$(MD) build/genm65
	@tools/m65_features.sh "$(M65_ADDRESS)" "$(M65_GATEWAY)" "$(M65_DNS)" < src/socket_features.p8 > $@.tmp
	@if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; echo "mega65 address: $(if $(M65_ADDRESS),$(M65_ADDRESS),dhcp)"; fi

# mega-ip, the MEGA65's TCP/IP stack, loaded by the driver from the SD card:
# built for bank 1 ($12000, BASIC's variable space), not the stock bank 4,
# so that banks 4 and 5 stay the program's; without what only BASIC uses
# and with the send ring out of mega-ip's window, for room there for code;
# three TCP sockets, the other two at $1b000 and $1d000 (docs/mega65.md)
MEGAIP_BANK1 = -D EXEC_BANK=1 -D RING_BUFFER_BANK=1 -D 'RING_BUFFER_BASE=$$8000' \
	-D 'TCP_OOO_BUFFER_BASE=$$9000' -D ML_ONLY=1 -D TX_RING_BANK=1 -D 'TX_RING_BASE=$$9800' \
	-D TCP_SOCKETS=3 -D 'EXTRA_SOCKETS_BASE=$$B000'
build/ETHML.BIN: $(wildcard $(MEGAIP_DIR)/src/*.asm) | build
	@test -f $(MEGAIP_DIR)/src/eth.asm || { echo "no mega-ip in $(MEGAIP_DIR): set MEGAIP_DIR"; exit 1; }
	@grep -q '^TCP_SOCKETS = ' $(MEGAIP_DIR)/src/eth.asm || { echo "$(MEGAIP_DIR) has no TCP_SOCKETS: mega-ip's prog8 branch"; exit 1; }
	64tass $(MEGAIP_DIR)/src/eth.asm --nostart -q $(MEGAIP_BANK1) -o $@

# NETZI.BIN: the Calypso net.bin API for the X16's serial / WiFi card with
# ZiModem (docs/netzi.md).  Its first page ($A000-$A0FF, netzi_front.asm)
# in front of a Prog8 library at $A100 (netzi.p8), in one 8 KB bank.
NETZISRCS = $(wildcard netzi/*.p8)
build/NETZI.BIN: netzi/netzi_front.asm $(NETZISRCS) | build
	$(PCC) -srcdirs netzi -target cx16 -asmlist -o build/netzi_lib.bin netzi/netzi.p8
	64tass --m65c02 --case-sensitive -Wall --nostart --quiet --list=build/netzi_front.list -o build/netzi_front.bin netzi/netzi_front.asm
	@test $$(wc -c < build/netzi_front.bin) -eq 256 || { echo "netzi_front.bin is not 256 bytes"; exit 1; }
	cat build/netzi_front.bin build/netzi_lib.bin > $@

# bin/ holds both files built, for programs that hand them out without
# 64tass or mega-ip (bin/README.md).  "make bins" copies new builds there;
# check-bins (part of check) builds them again and fails when bin/'s
# differ.  ETHML.BIN only where MEGAIP_DIR has mega-ip, at ETHML_COMMIT
ETHML_COMMIT = 9a22d06
bins: build/ETHML.BIN build/NETZI.BIN
	cp build/ETHML.BIN build/NETZI.BIN bin/

check-bins: build/NETZI.BIN
	@cmp -s build/NETZI.BIN bin/NETZI.BIN || { echo "bin/NETZI.BIN is not what netzi/ builds: make bins"; exit 1; }
	@if test -f $(MEGAIP_DIR)/src/eth.asm; then \
		$(MAKE) -s build/ETHML.BIN MEGAIP_DIR=$(MEGAIP_DIR) && \
		{ cmp -s build/ETHML.BIN bin/ETHML.BIN || { echo "bin/ETHML.BIN is not what $(MEGAIP_DIR) builds (at $$(git -C $(MEGAIP_DIR) rev-parse --short HEAD), bin/ is $(ETHML_COMMIT)): make bins, and ETHML_COMMIT"; exit 1; }; }; \
	else echo "check-bins: no mega-ip in $(MEGAIP_DIR) (set MEGAIP_DIR): ETHML.BIN not checked"; fi

# syntax / semantic check of every program with both compilers
# ("condition is always true/false" is left out: the feature switches in
# socket_features.p8 and MAX_RECV are constants on purpose, so the code they
# turn off folds away)
check: $(CONFIG) $(M65FEATURES) check-bins
	@for pt in main:c64 main:cx16 nk:c64 nk:cx16 nettest:c64 nettest:cx16 ntp:c64 ntp:cx16 \
			netbench:c64 netbench:cx16 stream:c64 soak:c64 soak:cx16 bigread:c64 ziprobe:cx16 zibaud:cx16 trailread:cx16; do \
		p=$${pt%:*}; t=$${pt#*:}; \
		{ \
			echo "check $$p ($$t)"; \
			$(PCC) -check -srcdirs build/gen:demo:demo/$$t:src:src/$$t -target $$t demo/$$p.p8 || exit 1; \
			$(PCCCHECK) -check -quiet -srcdirs build/gen:demo:demo/$$t:src:src/$$t -target $$t demo/$$p.p8 > build/check.log 2>&1 \
				|| { cat build/check.log; exit 1; }; \
			grep -h "WARN\|ERROR" build/check.log | grep -v "condition is always \(true\|false\)" || true; \
		}; \
	done
	@# the X16 with ZiModem (demo/cx16zi before demo/cx16 and src/cx16)
	@for p in nettest soak nk; do \
		echo "check $$p (cx16 zimodem)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/cx16zi:demo/cx16:src:src/cx16 -target cx16 demo/$$p.p8 || exit 1; \
		$(PCCCHECK) -check -quiet -srcdirs build/gen:demo:demo/cx16zi:demo/cx16:src:src/cx16 -target cx16 demo/$$p.p8 > build/check.log 2>&1 \
			|| { cat build/check.log; exit 1; }; \
		grep -h "WARN\|ERROR" build/check.log | grep -v "condition is always \(true\|false\)" || true; \
	done
	@# the C64 with the WiC64 (demo/c64wic before demo/c64 and src/c64)
	@for p in nettest soak nk main; do \
		echo "check $$p (c64 wic64)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/c64wic:demo/c64:src:src/c64 -target c64 demo/$$p.p8 || exit 1; \
		$(PCCCHECK) -check -quiet -srcdirs build/gen:demo:demo/c64wic:demo/c64:src:src/c64 -target c64 demo/$$p.p8 > build/check.log 2>&1 \
			|| { cat build/check.log; exit 1; }; \
		grep -h "WARN\|ERROR" build/check.log | grep -v "condition is always \(true\|false\)" || true; \
	done
	@# the C64 with Meatloaf (demo/c64ml before demo/c64 and src/c64)
	@for p in nettest soak; do \
		echo "check $$p (c64 meatloaf)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/c64ml:demo/c64:src:src/c64 -target c64 demo/$$p.p8 || exit 1; \
		$(PCCCHECK) -check -quiet -srcdirs build/gen:demo:demo/c64ml:demo/c64:src:src/c64 -target c64 demo/$$p.p8 > build/check.log 2>&1 \
			|| { cat build/check.log; exit 1; }; \
		grep -h "WARN\|ERROR" build/check.log | grep -v "condition is always \(true\|false\)" || true; \
	done
	@# the MEGA65 (p8p8 only: prog8c's mega65 target is a 6502)
	@for p in nettest soak main netbench stream; do \
		echo "check $$p (mega65, p8c only)"; \
		$(PCC) -check -srcdirs build/genm65:build/gen:demo:demo/mega65:src:src/mega65 -target mega65 demo/$$p.p8 || exit 1; \
	done
	@# the RP6502 (p8c only: prog8c has no rp6502 target)
	@for p in nettest main soak netbench; do \
		echo "check $$p (rp6502, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/rp6502:src:src/rp6502 -target rp6502 demo/$$p.p8 || exit 1; \
	done
	@# the F256K2's W6100 and WizFi360, the F256K's MicroKernel (p8c only: prog8c has no f256 target)
	@for p in nettest main soak netbench; do \
		echo "check $$p (f256, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/f256:src:src/f256 -target f256 demo/$$p.p8 || exit 1; \
		echo "check $$p (f256flat, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/f256:src:src/f256 -target f256flat demo/$$p.p8 || exit 1; \
		echo "check $$p (f256wifi, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/f256wifi:demo/f256:src:src/f256 -target f256 demo/$$p.p8 || exit 1; \
		echo "check $$p (f256k, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/f256k:demo/f256:src:src/f256 -target f256 demo/$$p.p8 || exit 1; \
	done
	@# NETZI.BIN's library (built whole: -check does not see the bank's end)
	@echo "check netzi (cx16 library)"
	@$(PCC) -srcdirs netzi -target cx16 -o build/netzi_check.bin netzi/netzi.p8 > build/check.log 2>&1 \
		|| { cat build/check.log; exit 1; }
	@$(PCCCHECK) -quiet -srcdirs netzi -target cx16 -out build/netzi-prog8c netzi/netzi.p8 > build/check.log 2>&1 \
		|| { cat build/check.log; exit 1; }
	@grep -h "WARN\|ERROR" build/check.log | grep -v "condition is always \(true\|false\)" || true
	@# p8p8 only (%overlay): prog8c has no overlays
	@for p in ovltest nettestovl nettestovl2 xmemtest xmemtestovl; do \
		echo "check $$p (c64, p8c only)"; \
		$(PCC) -check -srcdirs build/gen:demo:demo/c64:src:src/c64 -target c64 demo/$$p.p8 || exit 1; \
	done

nettest: build/nettestc64.prg

# run the socket tests on the C64 Ultimate against a local nettestd
run-nettest: build/nettestc64.prg
	PORT=$(PORT) tools/c64u_nettest.sh build/nettestc64.prg

# the socket tests on the C64 Ultimate with Meatloaf's network device on its
# IEC bus (the log goes to the server through the UCI)
run-ml-nettest: build/nettestc64ml.prg
	PORT=$(PORT) tools/c64u_nettest.sh build/nettestc64ml.prg

run-ml-soak: build/soakc64ml.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/c64u_nettest.sh build/soakc64ml.prg --soak-minutes $(SOAK_MINUTES)

# the same soak, using Meatloaf's drive 9 in the middle of each connection
# (demo/c64mld/soak_hook.p8: it writes the file SOAKREF to the drive's root)
run-ml-drive-soak: build/soakc64mld.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/c64u_nettest.sh build/soakc64mld.prg --soak-minutes $(SOAK_MINUTES)

# and with the Ultimate's own IEC drive 11 in place of Meatloaf's drive 9
# (demo/c64mld11/soak_drive.p8: SOAKREF goes to the drive's partition 2)
run-ml-drive11-soak: build/soakc64mld11.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/c64u_nettest.sh build/soakc64mld11.prg --soak-minutes $(SOAK_MINUTES)

# the socket tests in VICE with an emulated WiC64 (tools/vice_nettest.sh;
# VICE_X64SC=path picks the x64sc)
run-vice-nettest: build/nettestc64wic.prg
	PORT=$(PORT) tools/vice_nettest.sh build/nettestc64wic.prg

run-vice-soak: build/soakc64wic.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/vice_nettest.sh build/soakc64wic.prg --soak-minutes $(SOAK_MINUTES)

# the socket tests in Xemu on the MEGA65's Ethernet (tools/xemu_nettest.sh:
# Linux, a TAP device; XEMU_HOST=host runs it there over ssh, with
# SERVER=that host's address)
run-xemu-nettest: build/nettestm65.prg build/ETHML.BIN
	PORT=$(PORT) tools/xemu_nettest.sh build/nettestm65.prg

run-xemu-soak: build/soakm65.prg build/ETHML.BIN
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/xemu_nettest.sh build/soakm65.prg --soak-minutes $(SOAK_MINUTES)

# the socket tests on a Picocomputer 6502 with Wi-Fi (tools/rp6502_nettest.sh;
# RP6502_HOST, RP6502_KEY: its telnet console; RP6502_PY: the SDK's rp6502.py)
run-rp6502-nettest: build/nettestrp.rp6502
	PORT=$(PORT) tools/rp6502_nettest.sh build/nettestrp.rp6502

run-rp6502-soak: build/soakrp.rp6502
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/rp6502_nettest.sh build/soakrp.rp6502 --soak-minutes $(SOAK_MINUTES)

# the socket tests on an F256K2 (its W6100; tools/f256_nettest.sh, over
# the USB debug port with foenixmgr; FOENIXMGR names the directory of a
# foenixmgr.ini with cpu=65c02).  run-f256wifi-nettest: its WizFi360
run-f256wifi-nettest: build/nettestf256wifi.pgz
	PORT=$(PORT) tools/f256_nettest.sh build/nettestf256wifi.pgz

run-f256-nettest: build/nettestf256.pgz
	PORT=$(PORT) tools/f256_nettest.sh build/nettestf256.pgz

# the same in the 65816's native mode with flat memory (f256flat)
run-f256flat-nettest: build/nettestf256flat.pgz
	PORT=$(PORT) tools/f256_nettest.sh build/nettestf256flat.pgz

# the socket tests on a MEGA65 over Ethernet (tools/m65_nettest.sh, with
# etherload; ETHML.BIN on its SD card; SHIFT + POUND before each run)
run-m65-nettest: build/nettestm65.prg
	PORT=$(PORT) tools/m65_nettest.sh build/nettestm65.prg

run-m65-soak: build/soakm65.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/m65_nettest.sh build/soakm65.prg --soak-minutes $(SOAK_MINUTES)

# p8p8 overlays (REU) on the C64 Ultimate: behavior and speed (see demo/ovltest.p8)
run-ovltest: build/ovltestc64.prg
	PORT=$(PORT) LOG=build/ovltest.log tools/c64u_nettest.sh build/ovltestc64.prg

# the test suite with the socket library in overlays (see demo/nettestovl*.p8)
run-nettestovl: build/nettestovlc64.prg
	PORT=$(PORT) LOG=build/nettestovl.log tools/c64u_nettest.sh build/nettestovlc64.prg
run-nettestovl2: build/nettestovl2c64.prg
	PORT=$(PORT) LOG=build/nettestovl2.log tools/c64u_nettest.sh build/nettestovl2c64.prg

# p8p8's xmem / xstream (the REU by name) with sockets (see demo/xmemtest.p8)
run-xmemtest: build/xmemtestc64.prg
	PORT=$(PORT) LOG=build/xmemtest.log tools/c64u_nettest.sh build/xmemtestc64.prg
run-xmemtestovl: build/xmemtestovlc64.prg
	PORT=$(PORT) LOG=build/xmemtestovl.log tools/c64u_nettest.sh build/xmemtestovlc64.prg

# reads of more than one UCI reply block: does the firmware send Data More? (demo/bigread.p8)
run-bigread: build/bigreadc64.prg
	PORT=$(PORT) LOG=build/bigread.log tools/c64u_nettest.sh build/bigreadc64.prg

# connection soak test on the C64 Ultimate (see demo/soak.p8)
SOAK_MINUTES ?= 30
run-soak: build/soakc64.prg
	PORT=$(PORT) LOG=build/soak.log TIMEOUT=$$(( $(SOAK_MINUTES) * 60 + 300 )) \
		tools/c64u_nettest.sh build/soakc64.prg --soak-minutes $(SOAK_MINUTES)

clean:
	$(RM) build/*

disk: $(PROGSC64)
	c1541 -format $(DISKNAME),52 $(DISKTYPE) $(DISK) > /dev/null
	c1541 -attach $(DISK) -write build/mainc64.prg main,p > /dev/null
	c1541 -attach $(DISK) -write build/nkc64.prg nk,p > /dev/null
	c1541 -attach $(DISK) -write build/nettestc64.prg nettest,p > /dev/null
	c1541 -attach $(DISK) -write build/ntpc64.prg ntp,p > /dev/null
	c1541 -attach $(DISK) -write build/streamc64.prg stream,p > /dev/null
	c1541 -attach $(DISK) -write build/soakc64.prg soak,p > /dev/null
	c1541 -attach $(DISK) -write build/ovltestc64.prg ovltestc64,p -write build/ovltestc64.non ovltestc64.non,p > /dev/null

emu:
	$(EMU)

emu-nk:	build/nkc64.prg
	$(EMU)

emu128:
	$(EMU128)

# stream to the C64 Ultimate: STREAM_ARGS go to tools/streamd.py,
# e.g. make run-stream STREAM_ARGS="--frames 1000 --vsync 0"
STREAM_ARGS ?= --frames 600
run-stream: build/streamc64.prg
	PORT=$$(($(PORT) + 1)) tools/c64u_stream.sh build/streamc64.prg $(STREAM_ARGS)

# a target whose recipe fails is deleted (used by the stream size check below)
.DELETE_ON_ERROR:

# the stream client uses 43df-7fff (hex) for its bitmap buffers: the program must end below
build/streamc64.prg: demo/stream.p8 $(SRCSC64) | build
	$(PCC) $(PCCARGSC64) -o $@ $<
	@end=$$(grep ' \.prog8_program_end$$' build/streamc64.vice-mon-list | cut -d' ' -f2); \
		if [ $$((0x$$end)) -gt $$((0x43df)) ]; then echo "stream: program ends at $$end, over 43df"; exit 1; fi

# run the ntp client on the C64 Ultimate and show its screen
# (C64U_HOST=address uses the REST API instead of the c64u tool)
run-ntp: build/ntpc64.prg
	@if [ -n "$$C64U_HOST" ]; then \
		curl -sSf -m 30 -X POST --data-binary @build/ntpc64.prg "http://$$C64U_HOST/v1/runners:run_prg" > /dev/null; \
	else \
		c64u runners run-prg-upload build/ntpc64.prg; \
	fi
	@sleep 8
	@python3 tools/c64screen.py

push-to-c64u:   clean build/mainc64.prg
	c64u runners run-prg-upload build/mainc64.prg

push-nk-to-c64u:   clean build/nkc64.prg
	c64u runners run-prg-upload build/nkc64.prg

#
# end-of-file
#
