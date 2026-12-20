/* combined-1120: how the wallet build of shear_hash.c gets its 128 MiB hash
 * buffer. Linked with -Wl,--wrap=mmap -Wl,--wrap=madvise, so every mapping
 * and every page hint the hash code asks for passes through here and is
 * counted.
 *
 * A MAP_HUGETLB request is counted and refused, as on a machine with no
 * reserved pages free: the wallet must not ask at all (on a machine that
 * mines, those pages are the miner's), and a test must not take them either.
 * A MADV_HUGEPAGE hint is counted and passed on to the kernel. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "shear_hash.h"

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/types.h>

static int g_hugetlb_asked = 0;
static int g_hint_calls = 0;
static int g_hint_unaligned = 0;
static size_t g_hint_bytes = 0;

void *__real_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off);
void *__wrap_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off) {
  if (flags & MAP_HUGETLB) {
    g_hugetlb_asked++;
    errno = ENOMEM;
    return MAP_FAILED;
  }
  return __real_mmap(addr, len, prot, flags, fd, off);
}

int __real_madvise(void *addr, size_t len, int advice);
int __wrap_madvise(void *addr, size_t len, int advice) {
  if (advice == MADV_HUGEPAGE) {
    const uintptr_t mask = ((uintptr_t)2 << 20) - 1;
    g_hint_calls++;
    g_hint_bytes += len;
    if (((uintptr_t)addr & mask) || ((uintptr_t)len & mask)) g_hint_unaligned++;
  }
  return __real_madvise(addr, len, advice);
}

/* Anonymous memory of this process now backed by transparent huge pages. */
static long anon_huge_kb(void) {
  FILE *f = fopen("/proc/self/smaps_rollup", "r");
  char line[256];
  long kb = -1;
  if (!f) return -1;
  while (fgets(line, sizeof line, f)) {
    if (sscanf(line, "AnonHugePages: %ld kB", &kb) == 1) break;
  }
  fclose(f);
  return kb;
}

#define MAX_HEADERS 16

/* argv[1]: how many headers to hash after the selftest (default 2, at most
 * 16). Header i has its own key, so the buffer is filled again for each. */
int main(int argc, char **argv) {
  int n = argc > 1 ? atoi(argv[1]) : 2;
  if (n < 2 || n > MAX_HEADERS) return 2;
  if (shear_hash_set_backend("interpreter") != 0) return 3;
  char vec[65];
  int ok = shear_selftest(vec);
  unsigned char out[32];
  char hex[MAX_HEADERS][65];
  for (int i = 0; i < n; i++) {
    unsigned char header[SHEAR_HEADER_LEN];
    memset(header, 0, sizeof header);
    header[0] = 1;
    header[4] = (unsigned char)(i + 1);
    header[5] = 0xb7;
    if (shear_hash(header, out) != 0) return 5;
    shear_hash_hex(out, hex[i]);
  }
  printf("selftest=%s ok=%d d1=%s d2=%s dall=", vec, ok, hex[0], hex[1]);
  for (int i = 0; i < n; i++) printf("%s%s", i ? "," : "", hex[i]);
  printf(" hugetlb_asked=%d hint_calls=%d hint_bytes=%zu hint_unaligned=%d anon_huge_kb=%ld\n",
         g_hugetlb_asked, g_hint_calls, g_hint_bytes, g_hint_unaligned, anon_huge_kb());
  return ok ? 0 : 4;
}
