/* Test driver for the shipped sheark_refuse_phone decision.
 * Not the miner, and not a flag the miner accepts.
 * A refusal returns before any connect. An allow may then connect.
 * Fixture "files" reads local facts under argv[4] through the shipped reader.
 */
/* _GNU_SOURCE declares syscall and the capability numbers for the test-only
 * drop below. The miner does not drop capabilities. */
#define _GNU_SOURCE
#include "phone_guard.h"

#include <netdb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

static void setm(ShearkHostFacts *f, const char *machine) {
  snprintf(f->machine, sizeof f->machine, "%s", machine);
}

static int load_fixture(ShearkHostFacts *f, const char *name) {
  memset(f, 0, sizeof *f);
  if (strcmp(name, "iphone") == 0) { setm(f, "iPhone14,2"); return 0; }
  if (strcmp(name, "ipad") == 0) { setm(f, "iPad13,4"); return 0; }
  if (strcmp(name, "ipod") == 0) { setm(f, "iPod9,1"); return 0; }
  if (strcmp(name, "iphone-lower") == 0) { setm(f, "iphone14,2"); return 0; }
  if (strcmp(name, "desktop") == 0) { setm(f, "x86_64"); return 0; }
  if (strcmp(name, "local") == 0) {
    sheark_read_local_facts(f);
    return 0;
  }
  return 2;
}

static int reach(const char *host, const char *port) {
  struct addrinfo hints;
  struct addrinfo *res = NULL;
  struct addrinfo *p;
  int fd = -1;
  int err;

  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;
  err = getaddrinfo(host, port, &hints, &res);
  if (err) return 3;
  for (p = res; p; p = p->ai_next) {
    fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
    if (fd < 0) continue;
    if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) break;
    close(fd);
    fd = -1;
  }
  freeaddrinfo(res);
  if (fd < 0) return 4;
  close(fd);
  return 0;
}

/* Root on the test host bypasses mode bits. Drop the two DAC capabilities so
 * a mode 000 fixture returns EACCES from stat or fopen. Product code does
 * not call this. */
static int drop_dac(void) {
  struct sheark_cap_hdr {
    uint32_t version;
    int pid;
  } hdr;
  struct sheark_cap_data {
    uint32_t effective;
    uint32_t permitted;
    uint32_t inheritable;
  } data[2];
  memset(&hdr, 0, sizeof hdr);
  memset(data, 0, sizeof data);
  hdr.version = 0x20080522;
  hdr.pid = 0;
  if (syscall(SYS_capget, &hdr, data) != 0) return 0;
  data[0].effective &= ~((1u << 1) | (1u << 2));
  data[0].permitted &= ~((1u << 1) | (1u << 2));
  data[0].inheritable &= ~((1u << 1) | (1u << 2));
  if (syscall(SYS_capset, &hdr, data) != 0) return 0;
  return 1;
}

int main(int argc, char **argv) {
  ShearkHostFacts facts;
  int rc;

  if (getenv("SHEARK_DROP_DAC") && !drop_dac()) return 9;
  if (argc < 2) return 2;
  if (strcmp(argv[1], "files") == 0) {
    if (argc < 5) return 2;
    sheark_read_local_facts_at(&facts, argv[4]);
  } else {
    rc = load_fixture(&facts, argv[1]);
    if (rc) return rc;
  }
  rc = sheark_refuse_phone(&facts, stderr);
  if (rc) return rc;
  if (argc >= 4 && argv[2][0] != '\0') return reach(argv[2], argv[3]);
  return 0;
}
