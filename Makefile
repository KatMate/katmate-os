# Katmate OS — base image build pipeline (ADR-011, LVM-thin per ADR-010 rev 2026-06)
#
# Layers are LVM thin volumes, NOT files. Requires root for lvm/mount/chroot:
#     sudo make foundation        # build + freeze vg0/vm_tpl_foundation
#
# App layers are not built here: they are built on the device by
# `katmate-vm build <layer>` (ADR-043, ADR-045).
#
# The target is .PHONY: an LV is not a file, so Make cannot stat a timestamp.
#
# External prerequisites, placed in out/ by their own sub-pipelines:
#     out/linux-image-katmate-microvm-amd64.deb   (custom MicroVM kernel, ADR-005)
#     out/vm-agent                                 (Rust vm-agent binary, ADR-039)
SHELL := /bin/bash
BUILD := build
OUT   := out
KERNEL_VERSION := 6.12.87
KERNEL_VMLINUZ := $(OUT)/vmlinuz-katmate-microvm-amd64-$(KERNEL_VERSION)
KERNEL_SRC_DIR ?= /home/host/katmate-kernels
VM_AGENT   := $(OUT)/vm-agent

.PHONY: all foundation

all: foundation

foundation: $(BUILD)/foundation.sh $(KERNEL_VMLINUZ) $(VM_AGENT)
	$(BUILD)/foundation.sh

# clear, guided failure for the kernel hook (foundation step only)
# The ADR-034 provenance sidecar rides along, conditionally: absent is not
# refused, so a kernel captured before the tool existed still builds. It is
# copied inside this rule rather than as a target of its own, because the two
# files must travel together and a separate target could copy one without the
# other. Consequence, stated rather than worked around: the sidecar arrives only
# when the kernel is (re)copied, so an out/ kernel already in place will not gain
# a sidecar until out/ is emptied.
$(KERNEL_VMLINUZ):
	@if [ -f "$(KERNEL_SRC_DIR)/$(notdir $(KERNEL_VMLINUZ))" ]; then \
	  mkdir -p $(OUT); \
	  cp "$(KERNEL_SRC_DIR)/$(notdir $(KERNEL_VMLINUZ))" "$@"; \
	  echo "Copied kernel: $@"; \
	  if [ -f "$(KERNEL_SRC_DIR)/$(notdir $(KERNEL_VMLINUZ)).provenance" ]; then \
	    cp "$(KERNEL_SRC_DIR)/$(notdir $(KERNEL_VMLINUZ)).provenance" "$@.provenance"; \
	    echo "Copied provenance sidecar: $@.provenance"; \
	  else \
	    echo "No provenance sidecar beside the source kernel (ADR-034: absent is not refused)"; \
	  fi; \
	else \
	  echo "MISSING: $@"; \
	  echo "  Custom MicroVM kernel (ADR-005). Expected source:"; \
	  echo "    $(KERNEL_SRC_DIR)/$(notdir $(KERNEL_VMLINUZ))"; \
	  echo "  Build it or set KERNEL_SRC_DIR=/path make foundation"; \
	  exit 1; \
	fi

# vm-agent is Rust now (ADR-039); copy the compiled binary here for the
# foundation build.
$(VM_AGENT):
	@echo "MISSING: $@"; \
	echo "  Build the Rust vm-agent and copy the binary here, e.g. from agent/:"; \
	echo "    cargo build --release && cp target/release/vm-agent $(VM_AGENT)"; \
	exit 1
