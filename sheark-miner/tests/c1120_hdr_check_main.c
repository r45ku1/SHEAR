/* combined-1120 bench helper: the wallet's header check, timed.
 *
 * Built as the wallet builds shear_hash.c (SHEAR_HASH_INTERPRETER_ONLY: light
 * mode, interpreter). Each check hashes one header with its own key, as each
 * block on chain has, and prints the wall time and the CPU time this thread
 * spent on it. Wall time above CPU time is time spent waiting for a core.
 *
 *   c1120_hdr_check <checks> <gap_ms> <cpu,cpu,...>
 *
 * The process is confined to the listed CPUs (the ones the miner under test
 * hashes on) and stays at normal priority, like a wallet. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include "shear_hash.h"

#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static double now_ms(clockid_t c) {
  struct timespec t;
  clock_gettime(c, &t);
  return (double)t.tv_sec * 1e3 + (double)t.tv_nsec / 1e6;
}

int main(int argc, char **argv) {
  if (argc != 4) return 2;
  int checks = atoi(argv[1]);
  int gap_ms = atoi(argv[2]);
  cpu_set_t set;
  CPU_ZERO(&set);
  char *list = strdup(argv[3]);
  if (!list) return 2;
  for (char *tok = strtok(list, ","); tok; tok = strtok(NULL, ",")) CPU_SET((unsigned)atoi(tok), &set);
  free(list);
  if (sched_setaffinity(0, sizeof(set), &set) != 0) {
    perror("sched_setaffinity");
    return 2;
  }
  if (shear_hash_set_backend("interpreter") != 0) return 3;
  char vec[65];
  int ok = shear_selftest(vec);
  printf("selftest %s %s\n", ok ? "ok" : "FAILED", vec);
  if (!ok) return 4;
  for (int i = 0; i < checks; i++) {
    unsigned char header[SHEAR_HEADER_LEN], out[32];
    char hex[65], hhex[SHEAR_HEADER_LEN * 2 + 1];
    memset(header, 0, sizeof header);
    header[0] = 1;
    header[4] = (unsigned char)(i + 1);
    header[5] = 0xb7;
    double w0 = now_ms(CLOCK_MONOTONIC), c0 = now_ms(CLOCK_THREAD_CPUTIME_ID);
    int rc = shear_hash(header, out);
    double w1 = now_ms(CLOCK_MONOTONIC), c1 = now_ms(CLOCK_THREAD_CPUTIME_ID);
    if (rc != 0) return 5;
    shear_hash_hex(out, hex);
    for (int j = 0; j < SHEAR_HEADER_LEN; j++) snprintf(hhex + j * 2, 3, "%02x", header[j]);
    printf("check %d wall_ms=%.2f cpu_ms=%.2f digest=%s header=%s\n", i, w1 - w0, c1 - c0, hex, hhex);
    fflush(stdout);
    usleep((useconds_t)gap_ms * 1000);
  }
  return 0;
}
