NODE_INC ?= $(shell node -e "const fs=require('fs'); const path=require('path'); const execDir=path.dirname(process.execPath); const prefix=process.config.variables.node_prefix||''; const cands=[prefix?path.join(prefix,'include','node'):'','/usr/local/include/node','/usr/include/node',path.join(execDir,'include','node'),path.join(execDir,'..','include','node')].filter(Boolean); for (const d of cands) { if (fs.existsSync(path.join(d,'node_api.h'))) { process.stdout.write(d.split(path.sep).join('/')); process.exit(0);} } process.exit(1)")
RX := $(abspath ../randomx)
RXLIB := $(RX)/build/librandomx.a
MINER := $(abspath ../../sheark-miner)
CC ?= cc
CFLAGS ?= -O2 -Wall -fPIC
# x86_64 public builds pin the ISA baseline, not the compiler's default, which
# can be higher (scripts/randomx_build.sh says why; scripts/isa_scan.py checks
# the addons). Build librandomx.a with that script too.
ARCH_M := $(shell uname -m 2>/dev/null)
# cmd or PowerShell with mingw32-make has no uname: the CPU is PROCESSOR_ARCHITECTURE.
ifeq ($(strip $(ARCH_M)),)
  ARCH_M := $(PROCESSOR_ARCHITECTURE)
endif
ifneq ($(filter x86_64 amd64 AMD64,$(ARCH_M)),)
  X86_BASELINE := -march=x86-64 -mtune=generic
endif
UNAME_S := $(shell uname -s 2>/dev/null)
ifeq ($(OS),Windows_NT)
  # Command-line CC= still wins. Plain `cc` is not this MinGW gcc.
  CC := gcc
  # N-API lives in node.exe. dlltool builds an import lib; do not link node.lib.
  # The GCC runtime and winpthreads are linked statically, so no
  # libgcc_s_seh-1.dll, libstdc++-6.dll or libwinpthread-1.dll ships (GPL
  # object code; see docs/licensing-audit.md). This needs a MinGW
  # with libstdc++.a and libwinpthread.a (MSYS2 UCRT64 has both). The gcc
  # driver ignores -static-libstdc++, hence -Bstatic around -lstdc++.
  # --whole-archive: the driver appends a dynamic -lpthread after our flags.
  LINKFLAGS := -shared
  NODE_IMPORT := win_node_import.a
  WIN_STATIC_RT := -static-libgcc -Wl,-Bstatic -lstdc++ -Wl,--whole-archive -lwinpthread -Wl,--no-whole-archive,-Bdynamic
  LIBSTDCXX := -pthread $(WIN_STATIC_RT)
else ifeq ($(UNAME_S),Darwin)
  LINKFLAGS := -bundle -undefined dynamic_lookup
  NODE_IMPORT :=
  LIBSTDCXX := -pthread -lstdc++
else
  # libgcc and libstdc++ are linked statically, so no pack ships
  # libstdc++.so.6 or libgcc_s.so.1 (docs/licensing-audit.md).
  # --exclude-libs hides the archived runtime inside the addon, so it never
  # binds to the libstdc++ that node itself loads. Fedora needs the
  # libstdc++-static package.
  LINKFLAGS := -shared -Wl,-z,noexecstack -Wl,--exclude-libs,ALL
  NODE_IMPORT :=
  LIBSTDCXX := -pthread -static-libgcc -Wl,-Bstatic -lstdc++ -Wl,-Bdynamic
  GCC_RT_CHECK := python3 ../../scripts/licenses/release_notices.py no-gcc-runtime
endif

.PHONY: all clean FORCE

# The pool's one C addon. The other two natives are Rust: crypto/native/qr/hqc and
# crypto/native/qr/binius-spend (the README says how they are built).
all: shearhash.node

# The archive the miner links too. cmake is asked on every build: it leaves
# the archive untouched when no source changed.
ifeq ($(OS),Windows_NT)
CMAKE_GEN ?= -G "MinGW Makefiles"
endif
$(RXLIB): FORCE
	bash ../../scripts/randomx_build.sh $(CMAKE_GEN)

FORCE:

# C sources. Do not compile with g++ — stdatomic.h is not C++ on this box.
# RandomX is C++, and Windows N-API symbols come from node.exe via the import lib.
# Every file the sources include: the miner's headers, the dataset_pages.c
# that shear_hash.c includes, and the two RandomX headers.
SHEARHASH_DEPS := $(wildcard $(MINER)/src/*.h) $(MINER)/src/dataset_pages.c $(RX)/src/randomx.h $(RX)/src/configuration.h
shearhash.node: shearhash.c $(MINER)/src/shear_hash.c $(MINER)/src/sha512.c $(MINER)/src/sha256.c $(SHEARHASH_DEPS) $(RXLIB) $(NODE_IMPORT)
	$(CC) $(X86_BASELINE) $(CFLAGS) $(LINKFLAGS) \
	  -I$(NODE_INC) -I$(MINER)/src -I$(RX)/src \
	  -o $@ shearhash.c $(MINER)/src/shear_hash.c $(MINER)/src/sha512.c $(MINER)/src/sha256.c $(RXLIB) \
	  $(NODE_IMPORT) $(LIBSTDCXX)
ifeq ($(OS),Windows_NT)
	python ../../scripts/licenses/release_notices.py no-mingw-runtime $@
endif
ifdef GCC_RT_CHECK
	$(GCC_RT_CHECK) $@
endif

win_node_import.a: win_node_import.def
	dlltool -d $< -l $@ -D node.exe

clean:
	rm -f shearhash.node win_node_import.a
