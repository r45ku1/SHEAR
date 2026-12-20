/* R37: the miner's check of a job's coinbase before it hashes. Not consensus.
 *
 * A job is a header. Leaf 0 of its merkle root is the coinbase:
 *   leaf  = sha256("shear-tx-digest-v2" || core || canon)
 *   canon = sha256("shear-tx-body-v2" || text)
 * The witness is the core half, the canonical text exactly as the node
 * hashes it, and the merkle siblings of leaf 0. The miner hashes them as
 * received, compares the root with the header's, and only then reads its
 * rows from the text.
 *
 * The reader takes one small grammar, the same set the reference check
 * (pool/src/job_witness.js) accepts: no white space, objects with strictly
 * rising printable-ASCII keys, lists, text of printable ASCII with no escape
 * but \" and \\, whole numbers up to 2^53-1 written the one way JSON writes
 * them, true, false, null, bytes as {"$b":"<lower-case hex>"} and big
 * numbers as {"$big":"<decimal>"}. Anything else is CB_FORM.
 *
 * Rulings (Raskul, 12 Nov 2026): rows, labels and certificate bytes only,
 * no key recompute; solo needs the pot row; a pool job's finder-fee row pays
 * this miner; there is no off switch. */
#include "cb_check.h"

#include <stdlib.h>
#include <string.h>

#include "sha256.h"

static const char DIGEST_DOMAIN[] = "shear-tx-digest-v2";
static const char BODY_DOMAIN[] = "shear-tx-body-v2";
static const char DEST_DOMAIN[] = "shear-silent-v1";
#define MERKLE_ROOT_AT 36

const char *cb_verdict_name(cb_verdict v) {
  switch (v) {
    case CB_OK: return "ok";
    case CB_MINE_BASE: return "mine_base";
    case CB_NO_PROOF: return "no_coinbase_proof";
    case CB_PROOF: return "coinbase_proof";
    case CB_FORM: return "coinbase_form";
    case CB_LABEL: return "label";
    case CB_NOT_PAID: return "not_paid";
    case CB_FINDER_NOT_MINE: return "finder_not_mine";
  }
  return "coinbase_form";
}

/* ---- hex ---- */

static int hex_nibble(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  return -1;
}

/* Exactly 64 lower-case hex characters to 32 bytes. */
static int hex32(const char *s, unsigned char out[32]) {
  if (!s || strlen(s) != 64) return -1;
  for (int i = 0; i < 32; i++) {
    int hi = hex_nibble(s[i * 2]);
    int lo = hex_nibble(s[i * 2 + 1]);
    if (hi < 0 || lo < 0) return -1;
    out[i] = (unsigned char)((hi << 4) | lo);
  }
  return 0;
}

/* A lower-case hex span equals these bytes. */
static int hex_span_is(const char *hex, size_t hex_len, const unsigned char *bytes, size_t n) {
  static const char digits[] = "0123456789abcdef";
  if (hex_len != n * 2) return 0;
  for (size_t i = 0; i < n; i++) {
    if (hex[i * 2] != digits[bytes[i] >> 4] || hex[i * 2 + 1] != digits[bytes[i] & 0xf]) return 0;
  }
  return 1;
}

/* ---- the reader ---- */

typedef enum { T_OBJ, T_ARR, T_BYTES, T_BIG, T_STR, T_NUM, T_TRUE, T_FALSE, T_NULL } vtype;

/* A value as the reader saw it. For T_STR and T_BYTES, p..p+n is the raw
 * text between the quotes (the hex for bytes). */
typedef struct {
  vtype type;
  const char *p;
  size_t n;
  int set;
  int byte_list;   /* T_ARR: every element a whole number 0..255 (or none) */
} val;

typedef struct {
  val self;
  val kind, dest20, note_commit, admit_pub;
} row;

typedef enum { R_OTHER, R_TOP, R_VOUT, R_ROW, R_REG, R_REG_ENTRY } role;

typedef struct {
  const char *s;
  size_t len;
  size_t at;
  val coinbase;
  val vout;
  val reg;
  row *rows;
  size_t rows_n, rows_cap;
  val *entries;
  size_t entries_n, entries_cap;
  row *cur;      /* the row whose fields are being read */
  int oom;
} reader;

static int parse_value(reader *r, int depth, role as, val *out);

/* A string in the grammar. On success *p and *n are the raw span between the quotes. */
static int parse_string(reader *r, const char **p, size_t *n) {
  if (r->at >= r->len || r->s[r->at] != '"') return -1;
  size_t i = r->at + 1;
  size_t start = i;
  for (;;) {
    if (i >= r->len) return -1;
    unsigned char c = (unsigned char)r->s[i];
    if (c == '"') break;
    if (c < 0x20 || c > 0x7e) return -1;
    if (c == '\\') {
      if (i + 1 >= r->len) return -1;
      char e = r->s[i + 1];
      if (e != '"' && e != '\\') return -1;
      i += 2;
      continue;
    }
    i += 1;
  }
  *p = r->s + start;
  *n = i - start;
  r->at = i + 1;
  return 0;
}

/* Next decoded character of a raw string span, or -1 at its end. */
static int next_char(const char *p, size_t n, size_t *i) {
  if (*i >= n) return -1;
  if (p[*i] == '\\') {
    int c = (unsigned char)p[*i + 1];
    *i += 2;
    return c;
  }
  return (unsigned char)p[(*i)++];
}

/* Order of two keys as decoded text. */
static int key_cmp(const char *a, size_t an, const char *b, size_t bn) {
  size_t i = 0, j = 0;
  for (;;) {
    int ca = next_char(a, an, &i);
    int cb = next_char(b, bn, &j);
    if (ca != cb) return ca < cb ? -1 : 1;
    if (ca < 0) return 0;
  }
}

static int span_is(const char *p, size_t n, const char *lit) {
  size_t m = strlen(lit);
  return n == m && memcmp(p, lit, m) == 0;
}

/* "0" or -?[1-9][0-9]* and at most 2^53-1 in size: the one way JSON writes a whole number. */
static int parse_number(reader *r) {
  size_t i = r->at;
  int neg = 0;
  if (i < r->len && r->s[i] == '-') { neg = 1; i += 1; }
  size_t start = i;
  while (i < r->len && r->s[i] >= '0' && r->s[i] <= '9') i += 1;
  size_t digits = i - start;
  if (digits == 0) return -1;
  if (r->s[start] == '0' && (digits > 1 || neg)) return -1;
  static const char MAX[] = "9007199254740991";
  if (digits > 16) return -1;
  if (digits == 16 && memcmp(r->s + start, MAX, 16) > 0) return -1;
  /* A fraction or an exponent is another number form: refuse it. */
  if (i < r->len && (r->s[i] == '.' || r->s[i] == 'e' || r->s[i] == 'E')) return -1;
  r->at = i;
  return 0;
}

static int literal(reader *r, const char *lit) {
  size_t m = strlen(lit);
  if (r->len - r->at < m || memcmp(r->s + r->at, lit, m) != 0) return -1;
  r->at += m;
  return 0;
}

static row *push_row(reader *r) {
  if (r->rows_n == r->rows_cap) {
    size_t cap = r->rows_cap ? r->rows_cap * 2 : 16;
    row *next = (row *)realloc(r->rows, cap * sizeof(row));
    if (!next) { r->oom = 1; return NULL; }
    r->rows = next;
    r->rows_cap = cap;
  }
  row *out = &r->rows[r->rows_n++];
  memset(out, 0, sizeof(*out));
  return out;
}

static val *push_entry(reader *r) {
  if (r->entries_n == r->entries_cap) {
    size_t cap = r->entries_cap ? r->entries_cap * 2 : 8;
    val *next = (val *)realloc(r->entries, cap * sizeof(val));
    if (!next) { r->oom = 1; return NULL; }
    r->entries = next;
    r->entries_cap = cap;
  }
  val *out = &r->entries[r->entries_n++];
  memset(out, 0, sizeof(*out));
  return out;
}

static int lower_hex_even(const char *p, size_t n) {
  if (n % 2) return 0;
  for (size_t i = 0; i < n; i++) if (hex_nibble(p[i]) < 0) return 0;
  return 1;
}

static int canonical_decimal(const char *p, size_t n) {
  size_t i = 0;
  if (n == 0) return 0;
  if (p[0] == '-') i = 1;
  if (i >= n) return 0;
  if (p[i] == '0') return n == 1;
  for (size_t k = i; k < n; k++) if (p[k] < '0' || p[k] > '9') return 0;
  return 1;
}

/* A whole number 0..255: an element of the byte list the reference reads as
   a Buffer ({"data":[...],"type":"Buffer"}). */
static int is_byte_number(const val *v) {
  if (v->type != T_NUM || !v->p || v->n == 0 || v->n > 3 || v->p[0] == '-') return 0;
  int x = 0;
  for (size_t i = 0; i < v->n; i++) x = x * 10 + (v->p[i] - '0');
  return x <= 255;
}

static int parse_object(reader *r, int depth, role as, val *out) {
  r->at += 1; /* '{' */
  out->type = T_OBJ;
  size_t keys = 0;
  const char *prev = NULL;
  size_t prev_n = 0;
  val only;
  memset(&only, 0, sizeof(only));
  val first;   /* the first key's value (for the two-key Buffer form) */
  memset(&first, 0, sizeof(first));
  int first_is_data = 0;
  row *mine = as == R_ROW ? r->cur : NULL;
  if (r->at < r->len && r->s[r->at] == '}') {
    r->at += 1;
    return 0;
  }
  for (;;) {
    const char *k;
    size_t kn;
    if (parse_string(r, &k, &kn) != 0) return -1;
    if (prev && key_cmp(prev, prev_n, k, kn) >= 0) return -1;
    prev = k;
    prev_n = kn;
    if (r->at >= r->len || r->s[r->at] != ':') return -1;
    r->at += 1;
    role child = R_OTHER;
    if (as == R_TOP && span_is(k, kn, "vout")) child = R_VOUT;
    else if (as == R_TOP && span_is(k, kn, "mineReg")) child = R_REG;
    val v;
    memset(&v, 0, sizeof(v));
    if (parse_value(r, depth + 1, child, &v) != 0) return -1;
    v.set = 1;
    keys += 1;
    only = v;
    if (keys == 1) {
      first = v;
      first_is_data = span_is(k, kn, "data");
    }
    if (as == R_TOP) {
      if (span_is(k, kn, "coinbase")) r->coinbase = v;
      else if (child == R_VOUT) r->vout = v;
      else if (child == R_REG) r->reg = v;
    } else if (mine) {
      if (span_is(k, kn, "kind")) mine->kind = v;
      else if (span_is(k, kn, "dest20")) mine->dest20 = v;
      else if (span_is(k, kn, "noteCommit")) mine->note_commit = v;
      else if (span_is(k, kn, "admitPub")) mine->admit_pub = v;
    }
    if (r->at >= r->len) return -1;
    if (r->s[r->at] == ',') { r->at += 1; continue; }
    if (r->s[r->at] == '}') { r->at += 1; break; }
    return -1;
  }
  /* The reference reads {"$hex":"<lower-case hex>"} and
     {"data":[0..255,...],"type":"Buffer"} as bytes and writes them back as
     {"$b":...}, so a text that holds either is not canonical: refuse it. */
  if (keys == 1 && span_is(prev, prev_n, "$hex") && only.type == T_STR && lower_hex_even(only.p, only.n)) return -1;
  if (keys == 2 && first_is_data && first.type == T_ARR && first.byte_list
      && span_is(prev, prev_n, "type") && only.type == T_STR && span_is(only.p, only.n, "Buffer")) return -1;
  /* An object whose only key is "$b" or "$big" is bytes or a big number, or nothing. */
  if (keys == 1 && span_is(prev, prev_n, "$b")) {
    if (only.type != T_STR || !lower_hex_even(only.p, only.n)) return -1;
    out->type = T_BYTES;
    out->p = only.p;
    out->n = only.n;
  } else if (keys == 1 && span_is(prev, prev_n, "$big")) {
    if (only.type != T_STR || !canonical_decimal(only.p, only.n)) return -1;
    out->type = T_BIG;
  }
  return 0;
}

static int parse_array(reader *r, int depth, role as, val *out) {
  r->at += 1; /* '[' */
  out->type = T_ARR;
  out->byte_list = 1;
  if (r->at < r->len && r->s[r->at] == ']') {
    r->at += 1;
    return 0;
  }
  for (;;) {
    val v;
    memset(&v, 0, sizeof(v));
    role child = R_OTHER;
    row *slot = NULL;
    if (as == R_VOUT) {
      slot = push_row(r);
      if (!slot) return -1;
      child = R_ROW;
    } else if (as == R_REG) {
      child = R_REG_ENTRY;
    }
    row *saved = r->cur;
    size_t slot_at = r->rows_n ? r->rows_n - 1 : 0;
    if (slot) r->cur = slot;
    int rc = parse_value(r, depth + 1, child, &v);
    r->cur = saved;
    if (rc != 0) return -1;
    v.set = 1;
    if (!is_byte_number(&v)) out->byte_list = 0;
    if (as == R_VOUT) r->rows[slot_at].self = v;
    if (as == R_REG) {
      val *e = push_entry(r);
      if (!e) return -1;
      *e = v;
    }
    if (r->at >= r->len) return -1;
    if (r->s[r->at] == ',') { r->at += 1; continue; }
    if (r->s[r->at] == ']') { r->at += 1; break; }
    return -1;
  }
  return 0;
}

static int parse_value(reader *r, int depth, role as, val *out) {
  if (r->at >= r->len) return -1;
  char c = r->s[r->at];
  /* Nesting is counted on objects and lists (bytes and big numbers are
   * written as objects, so they count too). The top object is level 1. */
  if ((c == '{' || c == '[') && depth > CB_MAX_DEPTH) return -1;
  if (c == '{') return parse_object(r, depth, as, out);
  if (c == '[') return parse_array(r, depth, as, out);
  if (c == '"') {
    out->type = T_STR;
    return parse_string(r, &out->p, &out->n);
  }
  if (c == 't') { out->type = T_TRUE; return literal(r, "true"); }
  if (c == 'f') { out->type = T_FALSE; return literal(r, "false"); }
  if (c == 'n') { out->type = T_NULL; return literal(r, "null"); }
  out->type = T_NUM;
  out->p = r->s + r->at;
  if (parse_number(r) != 0) return -1;
  out->n = (size_t)(r->s + r->at - out->p);
  return 0;
}

/* ---- the check ---- */

static void sha256_2(const unsigned char *a, size_t an, const unsigned char *b, size_t bn, unsigned char out[32], unsigned char *scratch) {
  memcpy(scratch, a, an);
  memcpy(scratch + an, b, bn);
  shear_sha256(scratch, an + bn, out);
}

static int is_bytes_of(const val *v, const unsigned char *want, size_t n) {
  return v->set && v->type == T_BYTES && hex_span_is(v->p, v->n, want, n);
}

static int is_bytes_len(const val *v, size_t n) {
  return v->set && v->type == T_BYTES && v->n == n * 2;
}

/* Two finder rows name the same dest: a well-formed dest20 is its own key,
   any other dest20 (missing, short, not bytes) is one shared key. */
static int same_dest_key(const val *a, const val *b) {
  int wa = is_bytes_len(a, 20), wb = is_bytes_len(b, 20);
  if (wa != wb) return 0;
  if (!wa) return 1;
  return memcmp(a->p, b->p, a->n) == 0;
}

static cb_verdict read_rows(const cb_job *job, reader *r) {
  if (!r->coinbase.set || r->coinbase.type != T_TRUE) return CB_FORM;
  if (!r->vout.set || r->vout.type != T_ARR) return CB_FORM;

  if (r->reg.set) {
    if (r->reg.type != T_ARR) return CB_MINE_BASE;
    for (size_t i = 0; i < r->entries_n; i++) {
      const val *e = &r->entries[i];
      if (!is_bytes_len(e, CB_CERT_LEN)) return CB_MINE_BASE;
      if (hex_span_is(e->p, 64, job->cert, 32) && !hex_span_is(e->p, e->n, job->cert, CB_CERT_LEN)) return CB_MINE_BASE;
    }
  }

  int pot = 0;
  int finder_elsewhere = 0;
  size_t finder_rows = 0;
  const val *finder_first = NULL;
  int finder_distinct = 0;
  for (size_t i = 0; i < r->rows_n; i++) {
    const row *o = &r->rows[i];
    if (o->self.type != T_OBJ && o->self.type != T_ARR && o->self.type != T_BYTES) return CB_FORM;
    int has_kind = o->kind.set && o->kind.type == T_STR && o->kind.n > 0;
    int is_pot = !has_kind || span_is(o->kind.p, o->kind.n, "pot");
    int is_finder = has_kind && span_is(o->kind.p, o->kind.n, "finder-fee");
    int is_mine = is_bytes_of(&o->dest20, job->dest20, 20);
    if (is_mine) {
      if (!is_bytes_of(&o->note_commit, job->note_commit, 32) || !is_bytes_len(&o->admit_pub, 32)) return CB_LABEL;
      if (is_pot) pot = 1;
    }
    if (is_finder) {
      finder_rows++;
      if (!is_mine) finder_elsewhere = 1;
      if (!finder_first) finder_first = &o->dest20;
      else if (!same_dest_key(finder_first, &o->dest20)) finder_distinct = 1;
    }
  }
  if (job->solo && !pot) return CB_NOT_PAID;
  /* Ruling D4 as amended (15 Nov 2026): finder rows that pay two or more
     distinct dests (the consensus work split) pass; one foreign row, or
     several that all pay one foreign dest, are refused. Rows that pay me were
     label-checked above. */
  /* Strict again (16 Nov 2026, "Back to strict D4"): a pot row for the same
     dest does not let one foreign finder dest pass (a pool with an empty batch
     could pay itself both). */
  if (!job->solo && finder_rows > 0 && finder_elsewhere && !finder_distinct) return CB_FINDER_NOT_MINE;
  return CB_OK;
}

cb_verdict cb_check_job(const cb_job *job) {
  if (!job) return CB_MINE_BASE;
  /* The miner's own inputs: its dest20, its label and its certificate for that dest. */
  if (!job->dest20 || !job->note_commit || !job->cert || job->cert_len != CB_CERT_LEN) return CB_MINE_BASE;
  {
    unsigned char buf[sizeof(DEST_DOMAIN) - 1 + 32];
    unsigned char digest[32];
    memcpy(buf, DEST_DOMAIN, sizeof(DEST_DOMAIN) - 1);
    memcpy(buf + sizeof(DEST_DOMAIN) - 1, job->cert, 32);
    shear_sha256(buf, sizeof(buf), digest);
    if (memcmp(digest, job->dest20, 20) != 0) return CB_MINE_BASE;
  }
  if (job->solo != 0 && job->solo != 1) return CB_MINE_BASE;

  if (!job->core_hex || !job->body || !job->has_branch) return CB_NO_PROOF;
  if (job->branch_n && !job->branch_hex) return CB_NO_PROOF;

  /* The proof: leaf 0 folded with its siblings is the header's merkle root. */
  if (!job->header || job->header_len != CB_HEADER_LEN) return CB_PROOF;
  unsigned char core[32];
  if (hex32(job->core_hex, core) != 0) return CB_PROOF;
  for (size_t i = 0; i < job->branch_n; i++) {
    unsigned char sib[32];
    if (hex32(job->branch_hex[i], sib) != 0) return CB_PROOF;
  }
  {
    size_t dom = sizeof(BODY_DOMAIN) - 1;
    unsigned char *text = (unsigned char *)malloc(dom + job->body_len + 1);
    if (!text) return CB_PROOF;
    unsigned char canon[32];
    memcpy(text, BODY_DOMAIN, dom);
    memcpy(text + dom, job->body, job->body_len);
    shear_sha256(text, dom + job->body_len, canon);
    free(text);

    unsigned char leaf_in[sizeof(DIGEST_DOMAIN) - 1 + 64];
    unsigned char h[32];
    memcpy(leaf_in, DIGEST_DOMAIN, sizeof(DIGEST_DOMAIN) - 1);
    memcpy(leaf_in + sizeof(DIGEST_DOMAIN) - 1, core, 32);
    memcpy(leaf_in + sizeof(DIGEST_DOMAIN) - 1 + 32, canon, 32);
    shear_sha256(leaf_in, sizeof(leaf_in), h);
    for (size_t i = 0; i < job->branch_n; i++) {
      unsigned char sib[32];
      unsigned char pair[64];
      hex32(job->branch_hex[i], sib);
      sha256_2(h, 32, sib, 32, h, pair);
    }
    if (memcmp(h, job->header + MERKLE_ROOT_AT, 32) != 0) return CB_PROOF;
  }

  /* The form, then the rows. */
  reader r;
  memset(&r, 0, sizeof(r));
  r.s = job->body;
  r.len = job->body_len;
  val top;
  memset(&top, 0, sizeof(top));
  cb_verdict verdict = CB_FORM;
  if (r.len > 0 && r.s[0] == '{' && parse_value(&r, 1, R_TOP, &top) == 0
      && r.at == r.len && top.type == T_OBJ && !r.oom) {
    verdict = read_rows(job, &r);
  }
  free(r.rows);
  free(r.entries);
  return verdict;
}
