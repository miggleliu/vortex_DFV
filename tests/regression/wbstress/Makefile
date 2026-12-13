ROOT_DIR := $(realpath ../../..)
include $(ROOT_DIR)/config.mk

PROJECT := wbstress

SRC_DIR := $(VORTEX_HOME)/tests/regression/$(PROJECT)

SRCS := $(SRC_DIR)/main.cpp

VX_SRCS := $(SRC_DIR)/kernel.cpp

OPTS ?= -i200

include ../common.mk

# DFV variant of the kernel (same workload; applies VORTEX_DFV_CSRS first). Use with: -k kernel_dfv.vxbin
all: kernel_dfv.vxbin

kernel_dfv.elf: $(SRC_DIR)/kernel_dfv.cpp $(SRC_DIR)/kernel.cpp
	$(VX_CXX) $(VX_CFLAGS) $(SRC_DIR)/kernel_dfv.cpp $(VX_LDFLAGS) -o $@

kernel_dfv.vxbin: kernel_dfv.elf
	OBJCOPY=$(VX_CP) $(VORTEX_HOME)/kernel/scripts/vxbin.py $< $@
