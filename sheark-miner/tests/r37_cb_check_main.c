/* R37 test main: run cb_check_job on one case file and print the verdict.
 * The driver (test_r37_cb_check_v12.js) writes one file per case of
 * crypto/vectors/job_witness_v1.json:
 *
 *   solo <0|1>
 *   dest20 <hex|->
 *   note <hex|->
 *   cert <hex|->
 *   header <hex>
 *   core <text|->
 *   branch <count|->
 *   <one sibling per line>
 *   body <byte count|->
 *   <the body bytes, exactly>
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "cb_check.h"

static char *g_buf;
static size_t g_len, g_at;

/* The next line without its newline, NUL-terminated in place. */
static char *next_line(void) {
  if (g_at >= g_len) return NULL;
  char *start = g_buf + g_at;
  char *nl = memchr(start, '\n', g_len - g_at);
  if (!nl) return NULL;
  *nl = 0;
  g_at = (size_t)(nl - g_buf) + 1;
  return start;
}

/* "<name> <value>": the value, or NULL when the line is not that field. */
static char *field(const char *name) {
  char *line = next_line();
  size_t n = strlen(name);
  if (!line || strncmp(line, name, n) != 0 || line[n] != ' ') return NULL;
  return line + n + 1;
}

static int unhex(const char *s, unsigned char *out, size_t cap, size_t *len) {
  size_t n = strlen(s);
  if (n % 2 || n / 2 > cap) return -1;
  for (size_t i = 0; i < n / 2; i++) {
    unsigned v;
    if (sscanf(s + i * 2, "%2x", &v) != 1) return -1;
    out[i] = (unsigned char)v;
  }
  *len = n / 2;
  return 0;
}

static int absent(const char *v) { return strcmp(v, "-") == 0; }

int main(int argc, char **argv) {
  if (argc != 2) { fprintf(stderr, "usage: r37_cb_check <case file>\n"); return 2; }
  FILE *f = fopen(argv[1], "rb");
  if (!f) { perror("open"); return 2; }
  fseek(f, 0, SEEK_END);
  long size = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (size < 0) return 2;
  g_buf = malloc((size_t)size + 1);
  if (!g_buf || fread(g_buf, 1, (size_t)size, f) != (size_t)size) return 2;
  fclose(f);
  g_len = (size_t)size;
  g_buf[g_len] = 0;

  cb_job job;
  memset(&job, 0, sizeof(job));
  unsigned char dest20[20], note[32], cert[512], header[512];
  size_t n = 0;
  char *v;

  if (!(v = field("solo"))) return 2;
  job.solo = atoi(v);

  if (!(v = field("dest20"))) return 2;
  if (!absent(v)) { if (unhex(v, dest20, sizeof(dest20), &n) != 0 || n != 20) return 2; job.dest20 = dest20; }
  if (!(v = field("note"))) return 2;
  if (!absent(v)) { if (unhex(v, note, sizeof(note), &n) != 0 || n != 32) return 2; job.note_commit = note; }
  if (!(v = field("cert"))) return 2;
  if (!absent(v)) { if (unhex(v, cert, sizeof(cert), &n) != 0) return 2; job.cert = cert; job.cert_len = n; }
  if (!(v = field("header"))) return 2;
  if (unhex(v, header, sizeof(header), &n) != 0) return 2;
  job.header = header;
  job.header_len = n;

  if (!(v = field("core"))) return 2;
  if (!absent(v)) job.core_hex = v;

  if (!(v = field("branch"))) return 2;
  const char **branch = NULL;
  if (!absent(v)) {
    long count = atol(v);
    if (count < 0 || count > 4096) return 2;
    job.has_branch = 1;
    job.branch_n = (size_t)count;
    branch = calloc((size_t)count + 1, sizeof(*branch));
    if (!branch) return 2;
    for (long i = 0; i < count; i++) {
      branch[i] = next_line();
      if (!branch[i]) return 2;
    }
    job.branch_hex = branch;
  }

  if (!(v = field("body"))) return 2;
  if (!absent(v)) {
    long count = atol(v);
    if (count < 0 || (size_t)count > g_len - g_at) return 2;
    job.body = g_buf + g_at;
    job.body_len = (size_t)count;
  }

  printf("%s\n", cb_verdict_name(cb_check_job(&job)));
  free(branch);
  free(g_buf);
  return 0;
}
