# The Node module for HQC-1: the Rust library (one pinned crate, built with its lock file) and
# the C file that hands it to Node. Linux and macOS; the Windows link line of the other native
# modules (../../Makefile) is not repeated here yet.
NODE_INC ?= $(shell node -e "const fs=require('fs'); const path=require('path'); const execDir=path.dirname(process.execPath); const prefix=process.config.variables.node_prefix||''; const cands=[prefix?path.join(prefix,'include','node'):'','/usr/local/include/node','/usr/include/node',path.join(execDir,'include','node'),path.join(execDir,'..','include','node')].filter(Boolean); for (const d of cands) { if (fs.existsSync(path.join(d,'node_api.h'))) { process.stdout.write(d.split(path.sep).join('/')); process.exit(0);} } process.exit(1)")
CC ?= cc
CFLAGS ?= -O2 -Wall -fPIC
HQC_TARGET ?= target
HQCLIB := $(HQC_TARGET)/release/libshear_qr_hqc.a
ifeq ($(shell uname -s 2>/dev/null),Darwin)
  LINKFLAGS := -bundle -undefined dynamic_lookup
  SYSLIBS := -lpthread
else
  LINKFLAGS := -shared -Wl,-z,noexecstack -Wl,--exclude-libs,ALL
  SYSLIBS := -lpthread -ldl -lm -static-libgcc
endif

.PHONY: all clean lib

all: shearhqc.node

lib:
	cargo build --release --locked --target-dir $(HQC_TARGET)

shearhqc.node: hqc_napi.c lib
	$(CC) $(CFLAGS) $(LINKFLAGS) -I$(NODE_INC) -o $@ hqc_napi.c $(HQCLIB) $(SYSLIBS)

clean:
	rm -f shearhqc.node
