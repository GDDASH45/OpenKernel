CC = gcc
AS = nasm
AR = ar
RANLIB = ranlib
HOST_CC ?= gcc

RELVERSION   := 0
SUBVERSION   := 2
PATCHVERSION := 0
EXTRAVERSION := -rc6

PRETTY_NAME := Cyber Diva

BUILD_DIR = build
KERNEL = $(BUILD_DIR)/kernel.bin
PLAIN_KERNEL = $(BUILD_DIR)/openkernel.elf.gz
PLAIN_KERNEL_ELF = $(BUILD_DIR)/openkernel.elf
OPENKERNEL_A = $(BUILD_DIR)/openkernel.a
LINUX_PROGRAM ?= $(BUILD_DIR)/openkernel
HOST_SOURCES = host/main.c
LOADER_OBJECT = $(BUILD_DIR)/c/loader/loader.o
KERNEL_PAYLOAD_OBJECT = $(BUILD_DIR)/kernel_payload.o

BUILD_NUMBER_FILE = .build_number

VERSION_DIR = include/generated
VERSION_HEADER = $(VERSION_DIR)/version.h
BUILDENV_HEADER = $(VERSION_DIR)/buildenv.h
VERSION = $(RELVERSION).$(SUBVERSION).$(PATCHVERSION)$(EXTRAVERSION)

MOD_DIR = $(BUILD_DIR)/mod
MOD_SOURCES = $(wildcard modules/*.c)
MOD_OBJS = $(patsubst modules/%.c,$(MOD_DIR)/%.mo,$(MOD_SOURCES))
MODULE_INSTALL_DIR = $(BUILD_DIR)/modules/$(VERSION)
MODULE_IMAGES = $(patsubst $(MOD_DIR)/%.mo,$(MODULE_INSTALL_DIR)/%.ko,$(MOD_OBJS))

# oconf configuration tools.
OCONF_DIR = scripts/oconf
OCONF_CONFIG = .config

# Embed the exact configuration used for this kernel build when requested.
PROC_CONF_ENABLED = $(shell grep -q '^CONFIG_PROC_CONF=y$' $(OCONF_CONFIG) 2>/dev/null && echo y)
ifeq ($(PROC_CONF_ENABLED),y)
PROC_CONF_OBJECT = $(BUILD_DIR)/proc_config.o
else
PROC_CONF_OBJECT =
endif
OCONF_PARSER = $(OCONF_DIR)/config-parser
OCONF_BUILDER = $(OCONF_DIR)/config-build

# Compiler flags.
CFLAGS = -m32 -std=gnu99 -ffreestanding -O2 -Wall -Wextra \
	-fno-pie -Iinclude -MMD -MP -DCONFIG_DRM_KERNELPANIC
ifeq ($(PROC_CONF_ENABLED),y)
CFLAGS += -DCONFIG_PROC_CONF
endif

LDFLAGS = -m32 -T linker.ld -ffreestanding -O2 \
	-nostdlib -fno-pie -no-pie

PLAIN_LDFLAGS = -m32 -T linker_plain.ld -ffreestanding -O2 \
	-nostdlib -fno-pie -no-pie -Wl,-e,_start -Wl,--emit-relocs

ASFLAGS = -f elf32
HOST_CFLAGS = -std=gnu99 -O2 -Wall -Wextra -Iinclude
MKFS_TOOLS = tools/mkfs.kfs tools/mkfs.okfs tools/mkfs.sokfs
OCONF_CFLAGS = -std=c11 -O2 -Wall -Wextra -Werror

ifeq ($(filter configured-build,$(MAKECMDGOALS)),configured-build)
# Find every .Ocfg file in the repository.
OCONF_FILES = $(shell find . -type f -name "*.Ocfg" \
	-not -path "./.git/*" \
	-not -path "./$(BUILD_DIR)/*")

# Collect all source paths declared in .Ocfg files.
OCONF_ALL_SOURCES = $(shell \
	for cfg in $(OCONF_FILES); do \
		dir=$$(dirname "$$cfg"); \
		awk -v dir="$$dir" '\
			function trim(s) { \
				sub(/^[ \t]+/, "", s); \
				sub(/[ \t\r]+$$/, "", s); \
				return s; \
			} \
			{ \
				line = trim($$0); \
				if (line == "" || line ~ /^#/) next; \
				eq = index(line, "="); \
				if (!eq) next; \
				key = trim(substr(line, 1, eq - 1)); \
				value = trim(substr(line, eq + 1)); \
				if (key == "SOURCE") print dir "/" value; \
			}' "$$cfg"; \
	done)

# Collect sources whose active CONFIG symbol is enabled in .config.
OCONF_ENABLED_SOURCES = $(shell \
	for cfg in $(OCONF_FILES); do \
		dir=$$(dirname "$$cfg"); \
		awk -v dir="$$dir" -v config_file="$(OCONF_CONFIG)" '\
			function trim(s) { \
				sub(/^[ \t]+/, "", s); \
				sub(/[ \t\r]+$$/, "", s); \
				return s; \
			} \
			BEGIN { \
				while ((getline line < config_file) > 0) { \
					if (line ~ /^CONFIG_[A-Za-z0-9_]+=y$$/) { \
						eq = index(line, "="); \
						enabled[substr(line, 1, eq - 1)] = 1; \
					} \
				} \
				close(config_file); \
			} \
			{ \
				line = trim($$0); \
				if (line == "" || line ~ /^#/) next; \
				eq = index(line, "="); \
				if (!eq) next; \
				key = trim(substr(line, 1, eq - 1)); \
				value = trim(substr(line, eq + 1)); \
				if (key == "CONFIG") config = value; \
				else if (key == "SOURCE" && enabled[config]) \
					print dir "/" value; \
			}' "$$cfg"; \
	done)

# Find ordinary C sources, excluding sources managed by .Ocfg files.
ALL_C_SOURCES = $(shell find . -name "*.c" \
	-not -path "./$(BUILD_DIR)/*" \
	-not -path "./loader/*" \
	-not -path "./modules/*" \
	-not -path "./host/*" \
	-not -path "./tools/*" \
	-not -path "./bionicbox/*" \
	-not -path "./scripts/*" \
	-not -path "./.git/*")

C_SOURCES = $(filter-out $(OCONF_ALL_SOURCES),$(ALL_C_SOURCES)) \
	$(sort $(OCONF_ENABLED_SOURCES))

# Find assembly sources.
ASM_SOURCES = $(shell find . -name "*.asm" \
	-not -path "./$(BUILD_DIR)/*" \
	-not -path "./.git/*")

C_OBJECTS = $(patsubst ./%.c,$(BUILD_DIR)/c/%.o,$(C_SOURCES))
ASM_OBJECTS = $(patsubst ./%.asm,$(BUILD_DIR)/asm/%.o,$(ASM_SOURCES))

else
OCONF_FILES =
OCONF_ALL_SOURCES =
OCONF_ENABLED_SOURCES =
ALL_C_SOURCES =
C_SOURCES =
ASM_SOURCES =
C_OBJECTS =
ASM_OBJECTS =
endif

# kernel/entry.asm provides the Multiboot entry point.
ENTRY_ASM = kernel/entry.asm
ENTRY_OBJ = $(BUILD_DIR)/asm/kernel/entry.o

# The plain image does not include the Multiboot entry point.
PLAIN_ASM_OBJECTS = $(filter-out $(ENTRY_OBJ),$(ASM_OBJECTS))

LOGO_OBJ = $(BUILD_DIR)/logo_bmp.o

# Kernel objects; loadable module objects are built only by the modules target.
PLAIN_OBJECTS = $(PLAIN_ASM_OBJECTS) $(C_OBJECTS) $(LOGO_OBJ) $(PROC_CONF_OBJECT)

# Objects included in the bootable kernel.
BOOT_OBJECTS = $(ENTRY_OBJ) $(PLAIN_OBJECTS)

# Collect object directories for per-directory built-in.a archives.
C_OBJECT_DIRS = $(sort $(dir $(C_OBJECTS)))
ASM_OBJECT_DIRS = $(sort $(dir $(ASM_OBJECTS)))

C_BUILTIN_ARCHIVES = $(addsuffix built-in.a,$(C_OBJECT_DIRS))
ASM_BUILTIN_ARCHIVES = $(addsuffix built-in.a,$(ASM_OBJECT_DIRS))
BUILTIN_ARCHIVES = $(C_BUILTIN_ARCHIVES) $(ASM_BUILTIN_ARCHIVES)

# Automatic dependency files.
DEPS = $(C_OBJECTS:.o=.d) $(MOD_OBJS:.mo=.d)

.PHONY: all configured-build clean linux run-linux os.iso patch_modules modules \
	oconf-tools mkfs-tools olddefconfig config-build version mrproper

# Generate .config first, then restart Make so source lists use it.
all:
	@$(MAKE) --no-print-directory olddefconfig
	@$(MAKE) --no-print-directory configured-build

mrproper:
	@$(MAKE) --no-print-directory clean
	@rm -rf .config

version:
	@echo "$(VERSION)"

configured-build: $(VERSION_HEADER) $(BUILDENV_HEADER) \
	$(OPENKERNEL_A) $(PLAIN_KERNEL) $(KERNEL) modules

# Generate the kernel version header.
$(VERSION_HEADER):
	@mkdir -p $(VERSION_DIR)
	@echo "GEN $@"
	@printf '%s\n' \
		'#ifndef OPENKERNEL_VERSION_H' \
		'#define OPENKERNEL_VERSION_H' \
		'' \
		'#define OPENKERNEL_VERSION_MAJOR $(RELVERSION)' \
		'#define OPENKERNEL_VERSION_MINOR $(SUBVERSION)' \
		'#define OPENKERNEL_VERSION_PATCH $(PATCHVERSION)' \
		'#define OPENKERNEL_VERSION_EXTRA "$(EXTRAVERSION)"' \
		'#define OPENKERNEL_VERSION "$(VERSION)"' \
		'#define OPENKERNEL_PRETTYNAME "$(PRETTY_NAME)"' \
		'' \
		'#endif' > $@

$(BUILDENV_HEADER):
	@mkdir -p $(VERSION_DIR)
	@echo "GEN $@"
	@printf '%s\n' \
		'#ifndef OPENKERNEL_BUILDENV_H' \
		'#define OPENKERNEL_BUILDENV_H' \
		'' \
		'#define OPENKERNEL_BUILDENV "$(shell uname -a)"' \
		'' \
		'#endif' > $@

# Compile C sources.
$(BUILD_DIR)/c/%.o: %.c $(VERSION_HEADER) $(BUILDENV_HEADER)
	@mkdir -p $(dir $@)
	@echo "CC $@"
	@$(CC) $(CFLAGS) -c $< -o $@

# Assemble NASM sources.
$(BUILD_DIR)/asm/%.o: %.asm
	@mkdir -p $(dir $@)
	@echo "AS $@"
	@$(AS) $(ASFLAGS) $< -o $@

# Individual source-path object targets.
# Example: make lib/ctype.o
define C_OBJECT_ALIAS
$(patsubst $(BUILD_DIR)/c/%.o,%.o,$(1)): $(1)
endef

$(foreach obj,$(C_OBJECTS),$(eval $(call C_OBJECT_ALIAS,$(obj))))

define ASM_OBJECT_ALIAS
$(patsubst $(BUILD_DIR)/asm/%.o,%.o,$(1)): $(1)
endef

$(foreach obj,$(ASM_OBJECTS),$(eval $(call ASM_OBJECT_ALIAS,$(obj))))

ifeq ($(filter configured-build,$(MAKECMDGOALS)),configured-build)
# Directory targets build every object below the requested source directory.
# Example: make lib/ builds lib/*.c, lib/**/*.c, and matching NASM sources.
SOURCE_DIRS = $(shell find . -mindepth 1 -type d \
	-not -path "./$(BUILD_DIR)/*" \
	-not -path "./.git/*" | sed 's#^./##')

define SOURCE_DIR_RULE
.PHONY: $(1)/
$(1)/: $(filter $(BUILD_DIR)/c/$(1)/%,$(C_OBJECTS)) \
	$(filter $(BUILD_DIR)/asm/$(1)/%,$(ASM_OBJECTS))
endef

$(foreach dir,$(SOURCE_DIRS),$(eval $(call SOURCE_DIR_RULE,$(dir))))

endif

# Compile loadable module objects.
$(MOD_DIR)/%.mo: modules/%.c $(VERSION_HEADER)
	@mkdir -p $(dir $@)
	@echo "CC $@"
	@$(CC) $(CFLAGS) -c $< -o $@

$(MODULE_INSTALL_DIR)/%.ko: $(MOD_DIR)/%.mo
	@mkdir -p $(dir $@)
	@echo "MODULE $@"
	@cp "$<" "$@"

modules: $(MODULE_IMAGES)

# Convert the bitmap logo into an ELF object.
$(LOGO_OBJ): kernel/video/logo.bmp
	@mkdir -p $(dir $@)
	@echo "OBJCOPY $@"
	@objcopy -I binary -O elf32-i386 -B i386 $< $@

ifeq ($(PROC_CONF_ENABLED),y)
# Turn .config into a read-only ELF object linked into the kernel image.
$(PROC_CONF_OBJECT): $(OCONF_CONFIG)
	@mkdir -p $(BUILD_DIR)
	@echo "OBJCOPY $@"
	@cp "$(OCONF_CONFIG)" "$(BUILD_DIR)/proc_config.bin"
	@cd "$(BUILD_DIR)" && objcopy -I binary -O elf32-i386 -B i386 \
		--rename-section .data=.rodata,alloc,load,readonly,data,contents \
		proc_config.bin proc_config.o
endif

# Generate a built-in.a archive for each C object directory.
define C_BUILTIN_RULE
$(1)built-in.a: $(filter $(1)%.o,$(C_OBJECTS))
	@rm -f "$$@"
	@echo "AR $$@"
	@$$(AR) rcsP "$$@" $$^
	@$$(RANLIB) "$$@"
endef

$(foreach dir,$(C_OBJECT_DIRS),$(eval $(call C_BUILTIN_RULE,$(dir))))

# Generate a built-in.a archive for each assembly object directory.
define ASM_BUILTIN_RULE
$(1)built-in.a: $(filter $(1)%.o,$(ASM_OBJECTS))
	@rm -f "$$@"
	@echo "AR $$@"
	@$$(AR) rcsP "$$@" $$^
	@$$(RANLIB) "$$@"
endef

$(foreach dir,$(ASM_OBJECT_DIRS),$(eval $(call ASM_BUILTIN_RULE,$(dir))))

# Combine all objects into openkernel.a.
$(OPENKERNEL_A): $(PLAIN_OBJECTS) $(BUILTIN_ARCHIVES)
	@mkdir -p $(dir $@)
	@rm -f "$@"
	@echo "AR $@"
	@$(AR) rcsP "$@" $(PLAIN_OBJECTS)
	@$(RANLIB) "$@"

# Build the plain kernel ELF at an address separate from the loader.
$(PLAIN_KERNEL_ELF): $(OPENKERNEL_A) linker_plain.ld
	@echo "LD $@"
	@$(CC) $(PLAIN_LDFLAGS) -o "$@" $(PLAIN_OBJECTS) -lgcc
	@test -f "$@"
	@if find "$@" -size +2M -print -quit | grep -q .; then echo "Kernel ELF exceeds loader decompression buffer (2 MiB)"; exit 1; fi
	@echo "KASLR RELOCS $@"
	@readelf -SW "$@" | grep -q "\\.rel\\." || { echo "KASLR requires retained ELF relocation sections"; exit 1; }
	@readelf -rW "$@" | grep -q "R_386_" || { echo "KASLR requires retained relocation entries"; exit 1; }
	@if readelf -rW "$@" | grep -E "R_386_" | grep -Ev "R_386_(NONE|32|PC32|PLT32)" >/dev/null; then echo "Unsupported KASLR relocation found"; exit 1; fi

# Compress the plain kernel for the Multiboot loader.
$(PLAIN_KERNEL): $(PLAIN_KERNEL_ELF)
	@echo "GZIP $@"
	@set -eu; tmp="$@.tmp"; \
	trap 'rm -f "$$tmp"' EXIT; \
	gzip -n -9 -c "$<" > "$$tmp"; \
	mv "$$tmp" "$@"

# Embed the compressed kernel as read-only data in the loader.
$(KERNEL_PAYLOAD_OBJECT): $(PLAIN_KERNEL)
	@mkdir -p $(dir $@)
	@echo "OBJCOPY $@"
	@cd "$(BUILD_DIR)" && objcopy -I binary -O elf32-i386 -B i386 \
		--rename-section .data=.rodata,alloc,load,readonly,data,contents \
		openkernel.elf.gz kernel_payload.o

$(LOADER_OBJECT): loader/loader.c
	@mkdir -p $(dir $@)
	@echo "CC $@"
	@$(CC) $(CFLAGS) -fno-builtin -c "$<" -o "$@"

# Build the uncompressed Multiboot loader with the compressed kernel payload.
$(KERNEL): $(ENTRY_OBJ) $(LOADER_OBJECT) $(KERNEL_PAYLOAD_OBJECT) linker.ld
	@mkdir -p $(dir $@)
	@echo "LD $@"
	@$(CC) $(LDFLAGS) -o "$@" $(ENTRY_OBJ) $(LOADER_OBJECT) \
		$(KERNEL_PAYLOAD_OBJECT) -lgcc
	@test -f "$@"
	@nm -n $(PLAIN_KERNEL_ELF) > Kernel.syms
	@if [ ! -f "$(BUILD_NUMBER_FILE)" ]; then echo 0 > "$(BUILD_NUMBER_FILE)"; fi
	@build=$$(cat "$(BUILD_NUMBER_FILE)"); \
	build=$$((build + 1)); \
	echo $$build > "$(BUILD_NUMBER_FILE)"; \
	echo "Kernel Image is ready! (build #$$build)"

# Build the host-side Linux program.
linux: all $(LINUX_PROGRAM)

$(LINUX_PROGRAM): $(HOST_SOURCES)
	@mkdir -p $(dir $@)
	@echo "HOST CC $@"
	@$(HOST_CC) $(HOST_CFLAGS) -o $@ $(HOST_SOURCES)


# Build host-side filesystem formatters.
tools/mkfs.kfs: tools/mkfs.kfs.c tools/mkfs_common.h include/fs/kfs.h
	@echo "HOST CC $@"
	@$(HOST_CC) $(HOST_CFLAGS) -o $@ tools/mkfs.kfs.c

tools/mkfs.okfs: tools/mkfs.okfs.c tools/mkfs_common.h \
	include/fs/okfs/okfs.h include/fs/okfs/okfs2_internal.h
	@echo "HOST CC $@"
	@$(HOST_CC) $(HOST_CFLAGS) -o $@ tools/mkfs.okfs.c

tools/mkfs.sokfs: tools/mkfs.sokfs.c tools/mkfs_common.h \
	include/fs/sokfs/sokfs.h
	@echo "HOST CC $@"
	@$(HOST_CC) $(HOST_CFLAGS) -o $@ tools/mkfs.sokfs.c

mkfs-tools: $(MKFS_TOOLS)

# Build the ISO after configuration has been generated and applied.
os.iso: $(shell find initramfs -type f) \
	boot/grub.cfg build_fs.sh copy_kernel.sh make_iso.sh
	@$(MAKE) --no-print-directory all
	@$(MAKE) --no-print-directory modules
	@mkdir -p iso/boot/grub
	@cp boot/grub.cfg iso/boot/grub/grub.cfg
	@./copy_kernel.sh
	@./build_fs.sh
	@./make_iso.sh

run-linux:
	@$(MAKE) --no-print-directory linux
	@$(MAKE) --no-print-directory os.iso
	@./$(LINUX_PROGRAM) $(QEMU_ARGS)

# Build the oconf configuration tools.
$(OCONF_PARSER): $(OCONF_DIR)/config-parser.c
	@echo "HOST CC $<"
	@$(HOST_CC) $(OCONF_CFLAGS) -o $@ $<

$(OCONF_BUILDER): $(OCONF_DIR)/config-build.c
	@echo "HOST CC $<"
	@$(HOST_CC) $(OCONF_CFLAGS) -o $@ $<

oconf-tools: $(OCONF_PARSER) $(OCONF_BUILDER)

# Generate configuration defaults from all .Ocfg files.
# Preserve existing .config values and default new options to n.
olddefconfig: $(OCONF_PARSER)
	@echo "OCONF: generating $(OCONF_CONFIG) from .Ocfg files"; \
	set -eu; \
	tmp_defaults=$$(mktemp); \
	tmp_unique=$$(mktemp); \
	trap 'rm -f "$$tmp_defaults" "$$tmp_unique"' EXIT; \
	find . -type d \( -name '.git' -o -path './$(BUILD_DIR)' \) -prune -o \
		-type f -name '*.Ocfg' -exec awk '\
			function trim(s) { \
				sub(/^[ \t]+/, "", s); \
				sub(/[ \t\r]+$$/, "", s); \
				return s; \
			} \
			function emit() { \
				if (config != "") \
					print config "=" default_value; \
			} \
			FNR == 1 { \
				if (NR > 1) emit(); \
				config = ""; \
				default_value = "n"; \
			} \
			{ \
				line = trim($$0); \
				if (line == "" || line ~ /^#/) next; \
				eq = index(line, "="); \
				if (!eq) next; \
				key = trim(substr(line, 1, eq - 1)); \
				value = trim(substr(line, eq + 1)); \
				if (key == "CONFIG") { \
					emit(); \
					config = value; \
					default_value = "n"; \
				} else if (key == "DEFAULT" && config != "") { \
					if (value == "y" || value == "n") \
						default_value = value; \
					else { \
						printf "oconf: invalid DEFAULT=%s\n", value > "/dev/stderr"; \
						exit 1; \
					} \
				} \
			} \
			END { emit(); }' {} + > "$$tmp_defaults"; \
	awk -F= '!seen[$$1]++' "$$tmp_defaults" > "$$tmp_unique"; \
	if [ ! -s "$$tmp_unique" ]; then \
		echo "oconf: no CONFIG entries found in .Ocfg files"; \
		exit 1; \
	fi; \
	echo "OCONF: generating $(OCONF_CONFIG) from .Ocfg files"; \
	./$(OCONF_PARSER) --olddefconfig \
		"$(OCONF_CONFIG)" "$$tmp_unique"

# Discover .Ocfg files and compile their enabled source entries.
config-build: olddefconfig $(OCONF_BUILDER)
	@./$(OCONF_BUILDER) .


# Report module sources. (DEPRECATED)
# Let People know its going away
patch_modules:
	@echo "Target patch_modules is deprecated and going away soon!"

# Remove generated build products.
clean:
	rm -rf $(BUILD_DIR) Kernel.syms openkernel \
		$(VERSION_HEADER) $(BUILDENV_HEADER)

DSK ?=

install:
	@if [ -z "$(DSK)" ]; then \
		echo "Error: Target disk (DSK) is not set."; \
		echo "Usage: make install DSK=sdb"; \
		exit 1; \
	fi
	sudo dd if=build/kernel.bin of=/dev/$(DSK) conv=fsync status=progress

-include $(DEPS)
