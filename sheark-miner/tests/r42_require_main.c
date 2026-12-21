/* R42 require-full must fail closed. SHEAR_TEST_FAIL simulates one
 * non-allocation failure. No dataset build and no mining.
 *
 * require: exit 1 only when set_backend returns 2 (the require-full refusal).
 * default: exit 0 when the hash stayed on light (rc 0, no full dataset).
 */
#include "shear_hash.h"

#include <stdio.h>
#include <string.h>

extern const char SHEAR_SELFTEST_HASH[];

int main(int argc, char **argv) {
  int require = argc > 1 && strcmp(argv[1], "require") == 0;
  int br;
  if (require) shear_hash_set_require_full(1);
  br = shear_hash_set_backend("jit-full");
  printf("rc %d\n", br);
  printf("backend %s\n", shear_hash_backend());
  printf("full %d\n", shear_hash_full_mode());
  printf("init_ms %ld\n", shear_hash_dataset_init_ms());
  printf("vector %s\n", SHEAR_SELFTEST_HASH);
  fflush(stdout);
  if (require) return br == 2 ? 1 : 0;
  return (br == 0 && !shear_hash_full_mode()) ? 0 : 1;
}
