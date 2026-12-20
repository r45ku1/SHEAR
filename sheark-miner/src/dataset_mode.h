/* R42/R44. Full-dataset page order and the startup card.
 *
 * No saved mode. shear_decide_full_mode keeps no static state, so the next
 * process start tries the full dataset again. Light mode is only a real
 * allocation failure. 1 GB, then 2 MB, then normal pages all stay full.
 *
 * The digest is the configured RandomX dataset (256 MiB + 4 MiB), the same
 * bytes as light mode. This is not the upstream 2080 MiB set.
 */
#ifndef SHEARK_DATASET_MODE_H
#define SHEARK_DATASET_MODE_H

#include <stddef.h>
#include <stdio.h>
#include <string.h>

#define SHEAR_DATASET_BASE_BYTES 268435456u
#define SHEAR_DATASET_EXTRA_BYTES 4194304u
#define SHEAR_DATASET_BYTES (SHEAR_DATASET_BASE_BYTES + SHEAR_DATASET_EXTRA_BYTES)
#define SHEAR_MIN_RAM_MIB 512u

#define SHEAR_SELFTEST_VECTOR "e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4"
#define SHEAR_SELFTEST_V1 "5d00a24233609829e59d6e83d9fcd2f262c4014e772a23024fd3db4e66ee2066"
#define SHEAR_SELFTEST_V2 "64d41fa97f5ebea8a7e2a2625b1824467ce9d081bf29b0b2ae0a7fe617599895"

#define SHEAR_LIGHT_FALLBACK_WARNING \
  "ShearK-Miner: FULL DATASET ALLOCATION FAILED — light mode.\n" \
  "ShearK-Miner: the full dataset could not be allocated on 1 GB pages, 2 MB huge pages, or normal pages.\n" \
  "ShearK-Miner: fix: enable huge pages (Linux: vm.nr_hugepages for 2 MB, hugepagesz=1G hugepages=N for 1 GB; Windows: Lock Pages in Memory / SeLockMemoryPrivilege) and free enough RAM for the dataset.\n" \
  "ShearK-Miner: this choice is not saved. The next start tries full mode again.\n"

#define SHEAR_REQUIRE_FULL_WARNING \
  "ShearK-Miner: --require-full refused to start. The full dataset could not be allocated.\n" \
  "ShearK-Miner: fix: enable huge pages (Linux: vm.nr_hugepages for 2 MB, hugepagesz=1G hugepages=N for 1 GB; Windows: Lock Pages in Memory / SeLockMemoryPrivilege) and free enough RAM for the dataset.\n" \
  "ShearK-Miner: this choice is not saved. The next start tries full mode again.\n"

#define SHEAR_NORMAL_PAGES_WARNING \
  "ShearK-Miner: full dataset is on normal pages. 1 GB pages and 2 MB huge pages were not available.\n" \
  "ShearK-Miner: fix: enable huge pages (Linux: vm.nr_hugepages for 2 MB, hugepagesz=1G hugepages=N for 1 GB; Windows: Lock Pages in Memory / SeLockMemoryPrivilege). Hashrate is lower on normal pages.\n"

#define SHEAR_PAGES_2MB_NOTE \
  "ShearK-Miner: 1 GB pages unavailable; full dataset is on 2 MB huge pages.\n"

#define SHEAR_DIGEST_MISMATCH_WARNING \
  "ShearK-Miner: full dataset digest does not match the light selftest vector. Full mode refused (the light digest wins).\n"

typedef enum shear_page_kind {
  SHEAR_PAGES_NONE = 0,
  SHEAR_PAGES_1GB = 1,
  SHEAR_PAGES_2MB = 2,
  SHEAR_PAGES_NORMAL = 3
} shear_page_kind;

typedef int (*shear_page_try_fn)(void *ctx);

typedef struct shear_page_order {
  shear_page_kind kind;
  int tried_1gb;
  int tried_2mb;
  int tried_normal;
} shear_page_order;

typedef struct shear_full_decision {
  int full;
  int light;
  int refuse;
  const char *warning;
} shear_full_decision;

typedef struct shear_startup_info {
  int full;
  shear_page_kind pages;
  int jit;
  const char *jit_platform;
  int threads;
  const int *affinity;
  int affinity_n;
  long dataset_init_ms;
  int selftest_ok;
  const char *selftest_hex;
  unsigned long ram_mib;
  int aes;
  int want_full;
} shear_startup_info;

static inline int shear_selftest_vector_ok(const char *hex) {
  return hex && strcmp(hex, SHEAR_SELFTEST_VECTOR) == 0;
}

static inline const char *shear_jit_platform(void) {
#if defined(_WIN32)
  return "windows";
#elif defined(__APPLE__)
  return "apple-map-jit";
#else
  return "posix";
#endif
}

static inline const char *shear_page_kind_name(shear_page_kind kind) {
  if (kind == SHEAR_PAGES_1GB) return "1GB";
  if (kind == SHEAR_PAGES_2MB) return "2MB";
  if (kind == SHEAR_PAGES_NORMAL) return "4K";
  return "none";
}

static inline int shear_pages_are_huge(shear_page_kind kind) {
  return kind == SHEAR_PAGES_1GB || kind == SHEAR_PAGES_2MB;
}

/* Calls try_1gb, then try_2mb, then try_normal. Stops at the first success.
 * A NULL trier counts as an attempt that failed. */
static inline shear_page_order shear_dataset_page_order(shear_page_try_fn try_1gb,
                                                        shear_page_try_fn try_2mb,
                                                        shear_page_try_fn try_normal,
                                                        void *ctx) {
  shear_page_order o;
  o.kind = SHEAR_PAGES_NONE;
  o.tried_1gb = 1;
  o.tried_2mb = 0;
  o.tried_normal = 0;
  if (try_1gb && try_1gb(ctx)) {
    o.kind = SHEAR_PAGES_1GB;
    return o;
  }
  o.tried_2mb = 1;
  if (try_2mb && try_2mb(ctx)) {
    o.kind = SHEAR_PAGES_2MB;
    return o;
  }
  o.tried_normal = 1;
  if (try_normal && try_normal(ctx)) o.kind = SHEAR_PAGES_NORMAL;
  return o;
}

static inline shear_full_decision shear_decide_full_mode(shear_page_kind kind, int require_full) {
  shear_full_decision d;
  d.full = 0;
  d.light = 0;
  d.refuse = 0;
  d.warning = NULL;
  if (kind == SHEAR_PAGES_1GB) {
    d.full = 1;
    return d;
  }
  if (kind == SHEAR_PAGES_2MB) {
    d.full = 1;
    d.warning = SHEAR_PAGES_2MB_NOTE;
    return d;
  }
  if (kind == SHEAR_PAGES_NORMAL) {
    d.full = 1;
    d.warning = SHEAR_NORMAL_PAGES_WARNING;
    return d;
  }
  if (require_full) {
    d.refuse = 1;
    d.warning = SHEAR_REQUIRE_FULL_WARNING;
    return d;
  }
  d.light = 1;
  d.warning = SHEAR_LIGHT_FALLBACK_WARNING;
  return d;
}

static inline void shear_spec_add(char *why, size_t cap, size_t *used, const char *part) {
  size_t n = strlen(part);
  size_t at = *used;
  if (at && at + 2 < cap) {
    why[at++] = ';';
    why[at++] = ' ';
  }
  if (at + n >= cap) n = cap - at - 1;
  if (n > 0 && at + 1 < cap) {
    memcpy(why + at, part, n);
    at += n;
  }
  why[at] = 0;
  *used = at;
}

/* 1 when the machine meets the full-dataset hashrate spec. buf is the line. */
static inline int shear_min_spec(unsigned long ram_mib, int jit, int aes,
                                shear_page_kind pages, int want_full, int got_full,
                                char *buf, size_t n) {
  char why[384];
  size_t used = 0;
  why[0] = 0;
  if (ram_mib < SHEAR_MIN_RAM_MIB)
    shear_spec_add(why, sizeof why, &used, "RAM is under the 512 MiB full-dataset minimum");
  if (!jit) shear_spec_add(why, sizeof why, &used, "JIT is off");
  if (!aes) shear_spec_add(why, sizeof why, &used, "no hardware AES");
  if (want_full && got_full && pages == SHEAR_PAGES_NORMAL)
    shear_spec_add(why, sizeof why, &used, "full dataset is on normal pages");
  if (want_full && !got_full)
    shear_spec_add(why, sizeof why, &used, "full dataset was not allocated");
  if (!why[0]) {
    snprintf(buf, n, "MEETS SPEC");
    return 1;
  }
  snprintf(buf, n, "BELOW SPEC: %s", why);
  return 0;
}

static inline void shear_format_startup(const shear_startup_info *in, char *buf, size_t n) {
  char spec[448];
  char aff[192];
  char initb[32];
  const char *hex = in->selftest_hex ? in->selftest_hex : "";
  const char *plat = in->jit_platform ? in->jit_platform : shear_jit_platform();
  size_t au = 0;
  aff[0] = 0;
  shear_min_spec(in->ram_mib, in->jit, in->aes, in->pages, in->want_full, in->full, spec, sizeof spec);
  if (!in->affinity || in->affinity_n <= 0) {
    snprintf(aff, sizeof aff, "none");
  } else {
    int i;
    for (i = 0; i < in->affinity_n && i < 64; i++) {
      int w = snprintf(aff + au, sizeof aff - au, "%s%d", i ? "," : "", in->affinity[i]);
      if (w < 0 || (size_t)w >= sizeof aff - au) break;
      au += (size_t)w;
    }
  }
  if (in->dataset_init_ms < 0) snprintf(initb, sizeof initb, "n/a");
  else snprintf(initb, sizeof initb, "%ld ms", in->dataset_init_ms);
  snprintf(buf, n,
           "ShearK-Miner startup\n"
           "mode: %s\n"
           "pages: %s\n"
           "jit: %s (%s)\n"
           "threads: %d\n"
           "affinity: %s\n"
           "dataset init: %s\n"
           "selftest: %s %s\n"
           "min-spec: %s\n",
           in->full ? "full" : "light",
           shear_page_kind_name(in->pages),
           in->jit ? "on" : "off",
           plat,
           in->threads,
           aff,
           initb,
           in->selftest_ok ? "ok" : "fail",
           hex,
           spec);
}

#endif
