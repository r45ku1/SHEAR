/* The Node module over the three HQC-1 functions of libshear_qr_hqc.a. Every argument is a
   Buffer of one exact length; anything else throws "qr_hqc_len". */
#include <node_api.h>
#include <stdint.h>

#define HQC_PK 2241
#define HQC_SK 2321
#define HQC_CT 4433
#define HQC_SS 32
#define HQC_SEED 32
#define HQC_M 16
#define HQC_SALT 16

int shear_hqc1_keygen(const uint8_t *seed, uint8_t *pk, uint8_t *sk);
int shear_hqc1_encaps(const uint8_t *pk, const uint8_t *m, const uint8_t *salt, uint8_t *ct, uint8_t *ss);
int shear_hqc1_decaps(const uint8_t *sk, const uint8_t *ct, uint8_t *ss);

/* The bytes of argument i when it is a Buffer of exactly `len` bytes, else NULL. */
static const uint8_t *bytes_of(napi_env env, napi_value v, size_t len) {
  bool is = false;
  void *data = NULL;
  size_t got = 0;
  if (napi_is_buffer(env, v, &is) != napi_ok || !is) return NULL;
  if (napi_get_buffer_info(env, v, &data, &got) != napi_ok || got != len) return NULL;
  return (const uint8_t *)data;
}

/* Wipe a buffer that held a secret. Through a volatile pointer: a plain memset that is the
   last use of a buffer may be dropped by the compiler. */
static void wipe(void *p, size_t n) {
  volatile uint8_t *v = (volatile uint8_t *)p;
  while (n--) *v++ = 0;
}

static napi_value fail(napi_env env, const char *what) {
  napi_throw_error(env, NULL, what);
  return NULL;
}

static napi_value pair_of(napi_env env, const char *a_name, const uint8_t *a, size_t a_len, const char *b_name, const uint8_t *b, size_t b_len) {
  napi_value out, av, bv;
  if (napi_create_object(env, &out) != napi_ok) return fail(env, "qr_hqc");
  if (napi_create_buffer_copy(env, a_len, a, NULL, &av) != napi_ok) return fail(env, "qr_hqc");
  if (napi_create_buffer_copy(env, b_len, b, NULL, &bv) != napi_ok) return fail(env, "qr_hqc");
  if (napi_set_named_property(env, out, a_name, av) != napi_ok) return fail(env, "qr_hqc");
  if (napi_set_named_property(env, out, b_name, bv) != napi_ok) return fail(env, "qr_hqc");
  return out;
}

static napi_value keygen_fn(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value argv[1];
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 1) return fail(env, "qr_hqc_len");
  const uint8_t *seed = bytes_of(env, argv[0], HQC_SEED);
  if (!seed) return fail(env, "qr_hqc_len");
  uint8_t pk[HQC_PK], sk[HQC_SK];
  napi_value out = NULL;
  /* One way out from here on, and the secret key is wiped on it whatever happened. */
  if (shear_hqc1_keygen(seed, pk, sk) == 0) out = pair_of(env, "publicKey", pk, HQC_PK, "secretKey", sk, HQC_SK);
  else fail(env, "qr_hqc");
  wipe(sk, sizeof sk);
  return out;
}

static napi_value encaps_fn(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value argv[3];
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 3) return fail(env, "qr_hqc_len");
  const uint8_t *pk = bytes_of(env, argv[0], HQC_PK);
  const uint8_t *m = bytes_of(env, argv[1], HQC_M);
  const uint8_t *salt = bytes_of(env, argv[2], HQC_SALT);
  if (!pk || !m || !salt) return fail(env, "qr_hqc_len");
  uint8_t ct[HQC_CT], ss[HQC_SS];
  napi_value out = NULL;
  if (shear_hqc1_encaps(pk, m, salt, ct, ss) == 0) out = pair_of(env, "ciphertext", ct, HQC_CT, "secret", ss, HQC_SS);
  else fail(env, "qr_hqc");
  wipe(ss, sizeof ss);
  return out;
}

static napi_value decaps_fn(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 2) return fail(env, "qr_hqc_len");
  const uint8_t *sk = bytes_of(env, argv[0], HQC_SK);
  const uint8_t *ct = bytes_of(env, argv[1], HQC_CT);
  if (!sk || !ct) return fail(env, "qr_hqc_len");
  uint8_t ss[HQC_SS];
  napi_value out = NULL;
  if (shear_hqc1_decaps(sk, ct, ss) != 0 || napi_create_buffer_copy(env, HQC_SS, ss, NULL, &out) != napi_ok) out = fail(env, "qr_hqc");
  wipe(ss, sizeof ss);
  return out;
}

static napi_value init(napi_env env, napi_value exports) {
  napi_property_descriptor props[] = {
    { "keygen", NULL, keygen_fn, NULL, NULL, NULL, napi_enumerable, NULL },
    { "encaps", NULL, encaps_fn, NULL, NULL, NULL, napi_enumerable, NULL },
    { "decaps", NULL, decaps_fn, NULL, NULL, NULL, napi_enumerable, NULL },
  };
  napi_define_properties(env, exports, sizeof props / sizeof props[0], props);
  return exports;
}

NAPI_MODULE(NODE_GYP_MODULE_NAME, init)
