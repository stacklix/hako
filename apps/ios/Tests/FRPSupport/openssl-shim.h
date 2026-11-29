// Linux test adapter only. The shipped iOS implementation uses CommonCrypto/Security.
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <stddef.h>
static inline int frp_md5(const void *data, size_t count, unsigned char *out) {
    unsigned int length = 0;
    return EVP_Digest(data, count, out, &length, EVP_md5(), NULL);
}
static inline int frp_pbkdf2(const void *password, size_t count, unsigned char *out) {
    return PKCS5_PBKDF2_HMAC_SHA1(password, (int)count, (const unsigned char *)"frp", 3, 64, 16, out);
}
static inline int frp_random(unsigned char *out, size_t count) { return RAND_bytes(out, (int)count); }
static inline EVP_CIPHER_CTX *frp_cfb_create(const void *key, const void *iv, int encrypt) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return NULL;
    if (EVP_CipherInit_ex(ctx, EVP_aes_128_cfb128(), NULL, key, iv, encrypt) != 1) { EVP_CIPHER_CTX_free(ctx); return NULL; }
    return ctx;
}
static inline int frp_cfb_update(EVP_CIPHER_CTX *ctx, const void *data, size_t count, unsigned char *out) {
    int length = 0;
    return EVP_CipherUpdate(ctx, out, &length, data, (int)count) == 1 ? length : -1;
}
static inline void frp_cfb_free(EVP_CIPHER_CTX *ctx) { EVP_CIPHER_CTX_free(ctx); }
