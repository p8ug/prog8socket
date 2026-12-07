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

PCC=p8c
PCCARGSC64=-srcdirs src:src/c64 -asmlist -target c64
PCCARGSC128=-srcdirs src:src/c128 -asmlist -target c128
PCCARGSCX16=-srcdirs src:src/cx16 -asmlist -target cx16

PROGS	= build/mainc64.prg build/nkc64.prg build/maincx16.prg build/nkcx16.prg
SRCS	= src/main.p8 src/nk.p8
SRCSC64	= $(SRCS) src/socket_uci.p8 src/netdrv_uci.p8
SRCSCX16= $(SRCS) src/socket_calypso.p8 src/netdrv_calypso.p8

all: build $(PROGS) disk

build:
	$(MD) build/

build/mainc64.prg: src/main.p8 $(SRCSC64)
	$(PCC) $(PCCARGSC64) -o $@ $<

build/main128.prg: $(DEMO128)
	$(PCC) $(PCCARGSC128) $<

build/nkc64.prg: src/nk.p8 $(SRCSC64)
	$(PCC) $(PCCARGSC64) -o $@ $<

build/maincx16.prg: src/main.p8 $(SRCSCX16)
	$(PCC) $(PCCARGSCX16) -o $@ $<

build/nkcx16.prg: src/nk.p8 $(SRCSCX16)
	$(PCC) $(PCCARGSCX16) -o $@ $<

clean:
	$(RM) build/*

disk:
	c1541 -format $(DISKNAME),52 $(DISKTYPE) $(DISK) > /dev/null
	c1541 -attach $(DISK) -write build/mainc64.prg main,p > /dev/null
	c1541 -attach $(DISK) -write build/nkc64.prg nk,p > /dev/null

emu:
	$(EMU)

emu-nk:	build/nk.prg
	$(EMU)

emu128:
	$(EMU128)

push-to-c64u:   clean build/mainc64.prg
	c64u runners run-prg-upload build/mainc64.prg

push-nk-to-c64u:   clean build/nkc64.prg
	c64u runners run-prg-upload build/nkc64.prg

#
# end-of-file
#
