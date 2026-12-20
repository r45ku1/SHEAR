/* R42/R44. Allocation order, force-full refusal, fallback warning, selftest
 * vector, and the startup card. Mocks stand in for the page allocators.
 * No dataset build and no mining. */
#include "dataset_mode.h"

#include <stdio.h>
#include <string.h>

static int g_fail = 0;

static void expect(int cond, const char *name) {
  if (cond) {
    printf("ok %s\n", name);
    return;
  }
  fprintf(stderr, "FAIL %s\n", name);
  g_fail = 1;
}

typedef struct {
  int fail_1gb;
  int fail_2mb;
  int fail_normal;
  char seq[64];
} Mock;

static void note(Mock *m, const char *s) {
  size_t n = strlen(m->seq);
  snprintf(m->seq + n, sizeof m->seq - n, "%s%s", n ? "," : "", s);
}

static int try_1gb(void *ctx) {
  Mock *m = (Mock *)ctx;
  note(m, "1gb");
  return !m->fail_1gb;
}

static int try_2mb(void *ctx) {
  Mock *m = (Mock *)ctx;
  note(m, "2mb");
  return !m->fail_2mb;
}

static int try_normal(void *ctx) {
  Mock *m = (Mock *)ctx;
  note(m, "4k");
  return !m->fail_normal;
}

static shear_page_order order_of(Mock *m) {
  return shear_dataset_page_order(try_1gb, try_2mb, try_normal, m);
}

static void test_order(void) {
  Mock m;
  shear_page_order o;
  shear_full_decision d;

  memset(&m, 0, sizeof m);
  o = order_of(&m);
  d = shear_decide_full_mode(o.kind, 0);
  expect(o.kind == SHEAR_PAGES_1GB && o.tried_1gb && !o.tried_2mb && !o.tried_normal, "order 1gb stops");
  expect(strcmp(m.seq, "1gb") == 0, "order 1gb attempts");
  expect(d.full && !d.light && !d.refuse && d.warning == NULL, "order 1gb is full");

  memset(&m, 0, sizeof m);
  m.fail_1gb = 1;
  o = order_of(&m);
  d = shear_decide_full_mode(o.kind, 0);
  expect(o.kind == SHEAR_PAGES_2MB && o.tried_1gb && o.tried_2mb && !o.tried_normal, "order 2mb stops");
  expect(strcmp(m.seq, "1gb,2mb") == 0, "order 2mb attempts");
  expect(d.full && !d.light && !d.refuse, "order 2mb is full");
  expect(d.warning && strstr(d.warning, "2 MB huge pages") != NULL, "order 2mb names the page");

  memset(&m, 0, sizeof m);
  m.fail_1gb = 1;
  m.fail_2mb = 1;
  o = order_of(&m);
  d = shear_decide_full_mode(o.kind, 0);
  expect(shear_pages_are_huge(SHEAR_PAGES_1GB) && shear_pages_are_huge(SHEAR_PAGES_2MB), "huge page kinds");
  expect(!shear_pages_are_huge(SHEAR_PAGES_NORMAL) && !shear_pages_are_huge(SHEAR_PAGES_NONE), "normal pages are not huge");
  expect(o.kind == SHEAR_PAGES_NORMAL && o.tried_1gb && o.tried_2mb && o.tried_normal, "order normal stops");
  expect(strcmp(m.seq, "1gb,2mb,4k") == 0, "order normal attempts");
  expect(d.full && !d.light && !d.refuse, "order normal stays full");
  expect(d.warning && strstr(d.warning, "normal pages") != NULL, "order normal warning");
  expect(d.warning && strstr(d.warning, "vm.nr_hugepages") != NULL, "order normal names huge pages");
  expect(d.warning && strstr(d.warning, "FULL DATASET ALLOCATION FAILED") == NULL, "order normal is not light");

  memset(&m, 0, sizeof m);
  m.fail_1gb = 1;
  m.fail_2mb = 1;
  m.fail_normal = 1;
  o = order_of(&m);
  expect(o.kind == SHEAR_PAGES_NONE && strcmp(m.seq, "1gb,2mb,4k") == 0, "order real failure attempts all");
}

static void test_fallback_and_force(void) {
  shear_full_decision light = shear_decide_full_mode(SHEAR_PAGES_NONE, 0);
  shear_full_decision again = shear_decide_full_mode(SHEAR_PAGES_2MB, 0);
  shear_full_decision forced = shear_decide_full_mode(SHEAR_PAGES_NONE, 1);

  expect(light.light && !light.full && !light.refuse, "light only after real failure");
  expect(light.warning && strstr(light.warning, "FULL DATASET ALLOCATION FAILED") != NULL, "fallback is loud");
  expect(light.warning && strstr(light.warning, "vm.nr_hugepages") != NULL, "fallback names huge pages");
  expect(light.warning && strstr(light.warning, "hugepagesz=1G") != NULL, "fallback names 1GB pages");
  expect(light.warning && strstr(light.warning, "Lock Pages in Memory") != NULL, "fallback names Windows lock");
  expect(light.warning && strstr(light.warning, "free enough RAM") != NULL, "fallback names memory");
  expect(light.warning && strstr(light.warning, "next start tries full mode") != NULL, "fallback is not saved");
  expect(again.full && !again.light && !again.refuse, "next start retries full");
  expect(forced.refuse && !forced.light && !forced.full, "require-full refuses");
  expect(forced.warning && strstr(forced.warning, "--require-full refused to start") != NULL, "require-full text");
  expect(forced.warning && strstr(forced.warning, "vm.nr_hugepages") != NULL, "require-full names the fix");
  expect(forced.warning && strstr(forced.warning, "free enough RAM") != NULL, "require-full names memory");
}

static void test_vector_and_card(void) {
  char card[1024];
  char spec[256];
  shear_startup_info info;
  int aff[4] = {0, 2, 4, 6};
  int meets;

  expect(shear_selftest_vector_ok(SHEAR_SELFTEST_VECTOR), "selftest vector");
  expect(strcmp(SHEAR_SELFTEST_VECTOR, "e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4") == 0,
         "selftest known digest");
  printf("vector %s\n", SHEAR_SELFTEST_VECTOR);
  expect(!shear_selftest_vector_ok(SHEAR_SELFTEST_V1), "selftest rejects v1");
  expect(!shear_selftest_vector_ok(SHEAR_SELFTEST_V2), "selftest rejects v2");
  expect(!shear_selftest_vector_ok(NULL), "selftest rejects null");
  expect(!shear_selftest_vector_ok(""), "selftest rejects empty");

  meets = shear_min_spec(8192, 1, 1, SHEAR_PAGES_2MB, 1, 1, spec, sizeof spec);
  expect(meets && strcmp(spec, "MEETS SPEC") == 0, "min-spec meets");
  meets = shear_min_spec(256, 0, 0, SHEAR_PAGES_NORMAL, 1, 1, spec, sizeof spec);
  expect(!meets && strstr(spec, "BELOW SPEC:") == spec, "min-spec below");
  expect(strstr(spec, "512 MiB") != NULL, "min-spec names ram");
  expect(strstr(spec, "JIT is off") != NULL, "min-spec names jit");
  expect(strstr(spec, "no hardware AES") != NULL, "min-spec names aes");
  expect(strstr(spec, "normal pages") != NULL, "min-spec names pages");
  meets = shear_min_spec(8192, 1, 1, SHEAR_PAGES_NONE, 1, 0, spec, sizeof spec);
  expect(!meets && strstr(spec, "full dataset was not allocated") != NULL, "min-spec names missing dataset");

  memset(&info, 0, sizeof info);
  info.full = 1;
  info.pages = SHEAR_PAGES_1GB;
  info.jit = 1;
  info.jit_platform = "apple-map-jit";
  info.threads = 4;
  info.affinity = aff;
  info.affinity_n = 4;
  info.dataset_init_ms = 1200;
  info.selftest_ok = 1;
  info.selftest_hex = SHEAR_SELFTEST_VECTOR;
  info.ram_mib = 16384;
  info.aes = 1;
  info.want_full = 1;
  shear_format_startup(&info, card, sizeof card);
  expect(strstr(card, "mode: full\n") != NULL, "card mode");
  expect(strstr(card, "pages: 1GB\n") != NULL, "card pages");
  expect(strstr(card, "jit: on (apple-map-jit)\n") != NULL, "card jit");
  expect(strstr(card, "threads: 4\n") != NULL, "card threads");
  expect(strstr(card, "affinity: 0,2,4,6\n") != NULL, "card affinity");
  expect(strstr(card, "dataset init: 1200 ms\n") != NULL, "card dataset timer");
  expect(strstr(card, "selftest: ok e9e9dee13e2240383e0bdfb65ae962f52d9962a2e3bebd7623d418464ceb8cd4\n") != NULL,
         "card selftest");
  expect(strstr(card, "min-spec: MEETS SPEC\n") != NULL, "card meets");

  info.full = 0;
  info.pages = SHEAR_PAGES_NONE;
  info.jit = 0;
  info.jit_platform = "windows";
  info.dataset_init_ms = -1;
  info.selftest_ok = 0;
  info.selftest_hex = SHEAR_SELFTEST_V1;
  info.ram_mib = 128;
  info.aes = 0;
  info.affinity = NULL;
  info.affinity_n = 0;
  shear_format_startup(&info, card, sizeof card);
  expect(strstr(card, "mode: light\n") != NULL, "card light mode");
  expect(strstr(card, "pages: none\n") != NULL, "card no pages");
  expect(strstr(card, "jit: off (windows)\n") != NULL, "card jit off");
  expect(strstr(card, "affinity: none\n") != NULL, "card no affinity");
  expect(strstr(card, "dataset init: n/a\n") != NULL, "card no timer");
  expect(strstr(card, "selftest: fail " SHEAR_SELFTEST_V1) != NULL, "card selftest fail");
  expect(strstr(card, "BELOW SPEC:") != NULL, "card below spec");
}

int main(void) {
  test_order();
  test_fallback_and_force();
  test_vector_and_card();
  return g_fail ? 1 : 0;
}
