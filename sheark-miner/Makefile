VERSION ?= 3.1
CC ?= cc
# GNU Make defaults CXX to g++ even when g++ is absent (WSL clang-only).
ifeq ($(origin CXX),default)
  CXX := c++
endif
CXX ?= c++
# WinLibs make sets CC=cc, which is not on PATH. OpenSSL is the MSYS build.
ifeq ($(OS),Windows_NT)
  ifeq ($(CC),cc)
    override CC := gcc
  endif
  ifeq ($(CXX),c++)
    override CXX := g++
  endif
endif
CFLAGS ?= -O3 -Wall -Wextra -std=c11 -fomit-frame-pointer
ifneq ($(OS),Windows_NT)
  UNAME := $(shell uname -s)
  ifeq ($(UNAME),Linux)
    CFLAGS += -pthread
    # Static libgcc and libstdc++ (RandomX is C++): no pack ships
    # libstdc++.so.6 or libgcc_s.so.1 (docs/licensing-audit.md decision 4).
    # Fedora needs the libstdc++-static package.
    LINUX_STATIC_RT := -static-libgcc -static-libstdc++
    GCC_RT_CHECK := python3 ../scripts/licenses/release_notices.py no-gcc-runtime
  endif
endif
# Public packs pin the x86_64 baseline, not the compiler's default, which can
# be higher (scripts/randomx_build.sh says why; scripts/isa_scan.py checks the
# binary). SHEARK_NATIVE=1 is a local opt-in for this machine only.
ARCH_M := $(shell uname -m 2>/dev/null)
# cmd or PowerShell with mingw32-make has no uname: the CPU is PROCESSOR_ARCHITECTURE.
ifeq ($(strip $(ARCH_M)),)
  ARCH_M := $(PROCESSOR_ARCHITECTURE)
endif
ifneq ($(filter x86_64 amd64 AMD64,$(ARCH_M)),)
  X86_BASELINE := -march=x86-64 -mtune=generic
endif
ifeq ($(SHEARK_NATIVE),1)
  X86_BASELINE :=
  CFLAGS += -march=native
endif
RX := $(abspath ../crypto/randomx)
RXBUILD := $(RX)/build
RXLIB := $(RXBUILD)/librandomx.a
INCLUDES := -Isrc -I$(RX)/src

ifeq ($(OS),Windows_NT)
  BIN := ShearK-Miner.exe
  # Do not -static and do not -L the MSYS lib dir: that steals libmingw32
  # (_gnu_exception_handler) and cannot link MSYS OpenSSL. Link the DLLs
  # by path. sheark-miner/pack/zip_windows.py copies them beside the exe.
  LIBS ?= -lws2_32 -lcrypt32 -ladvapi32 -pthread
  # The GCC runtime and winpthreads are static so their DLLs never ship
  # (docs/licensing-audit.md decision 4). --whole-archive because the driver
  # appends a dynamic -lpthread after these flags.
  WIN_STATIC_RT := -static-libgcc -static-libstdc++ -Wl,-Bstatic,--whole-archive -lwinpthread -Wl,--no-whole-archive,-Bdynamic
  CMAKE_GEN ?= -G "MinGW Makefiles"
  OPENSSL_BIN ?= C:/msys64/mingw64/bin
  OPENSSL_INC ?= C:/msys64/mingw64/include
  CFLAGS += -I$(OPENSSL_INC)
  OPENSSL_DLLS := $(OPENSSL_BIN)/libssl-3-x64.dll $(OPENSSL_BIN)/libcrypto-3-x64.dll
else
  BIN := ShearK-Miner
  LIBS ?= -pthread -lm -lssl -lcrypto
  CMAKE_GEN ?=
  OPENSSL_DLLS :=
  WIN_STATIC_RT :=
endif

# macOS Homebrew OpenSSL is keg-only. Public packs pass OPENSSL_PREFIX.
ifneq ($(OPENSSL_PREFIX),)
  CFLAGS += -I$(OPENSSL_PREFIX)/include
  LIBS += -L$(OPENSSL_PREFIX)/lib
endif

OBJS := src/sheark_miner.o src/shear_hash.o src/sha256.o src/sha512.o src/stratum_tls.o src/cb_check.o src/phone_guard.o

.PHONY: all clean selftest randomx FORCE

all: $(BIN)

randomx: $(RXLIB)

# cmake is asked on every build. It knows every source of the archive (the
# assembly includes too) and leaves the archive untouched when none changed,
# so nothing that links it is rebuilt for nothing. A prerequisite list here
# could only go stale, and a stale archive links against symbols the sources
# have since gained.
$(RXLIB): FORCE
	SHEARK_NATIVE=$(SHEARK_NATIVE) RANDOMX_BUILD_DIR=$(RXBUILD) bash ../scripts/randomx_build.sh $(CMAKE_GEN)

FORCE:

# The compiler writes each object's dependency list as it builds it (-MMD:
# every file the source includes, the included dataset_pages.c, the shared
# stamp and randomx.h too; -MP: a deleted header does not break the build),
# and make reads the lists back. A hand-kept list could only go stale. A tree
# with no objects yet builds every object, so it needs no list.
DEPFLAGS := -MMD -MP
src/%.o: src/%.c
	$(CC) $(X86_BASELINE) $(CFLAGS) $(DEPFLAGS) $(INCLUDES) -c -o $@ $<

-include $(OBJS:.o=.d)

$(BIN): $(RXLIB) $(OBJS)
	$(CXX) $(X86_BASELINE) $(CFLAGS) -o $@ $(OBJS) $(RXLIB) $(OPENSSL_DLLS) $(LIBS) $(WIN_STATIC_RT) $(LINUX_STATIC_RT)
ifeq ($(OS),Windows_NT)
	python pack/zip_windows.py --stage
endif
ifdef GCC_RT_CHECK
	$(GCC_RT_CHECK) $@
endif

selftest: $(BIN)
	./$(BIN) --selftest

clean:
	rm -f $(BIN) src/*.o src/*.d
	rm -rf $(RXBUILD)
