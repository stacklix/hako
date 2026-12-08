// Linux test backend. Production iOS uses CryptoKit, CommonCrypto and Security.
#include <openssl/evp.h>
#include <openssl/kdf.h>
#include <openssl/rand.h>
#include <stddef.h>

static inline int proxy_random(unsigned char *out, size_t count) { return RAND_bytes(out, (int)count); }
static inline int proxy_digest(const void *data, size_t count, int sha224, unsigned char *out) {
    unsigned int size = 0;
    return EVP_Digest(data, count, out, &size, sha224 ? EVP_sha224() : EVP_md5(), NULL);
}
static inline int proxy_hkdf(const void *master, size_t size, const void *salt, size_t salt_size, unsigned char *out) {
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, NULL);
    if (!ctx) return 0;
    size_t count = size;
    int ok = EVP_PKEY_derive_init(ctx) > 0 && EVP_PKEY_CTX_set_hkdf_md(ctx, EVP_sha1()) > 0
        && EVP_PKEY_CTX_set1_hkdf_salt(ctx, salt, (int)salt_size) > 0
        && EVP_PKEY_CTX_set1_hkdf_key(ctx, master, (int)size) > 0
        && EVP_PKEY_CTX_add1_hkdf_info(ctx, (const unsigned char *)"ss-subkey", 9) > 0
        && EVP_PKEY_derive(ctx, out, &count) > 0 && count == size;
    EVP_PKEY_CTX_free(ctx);
    return ok;
}
static inline int proxy_aead(const void *bytes, size_t size, const void *key, const void *nonce,
                            int algorithm, int encrypt, unsigned char *out) {
    if (!encrypt && size < 16) return -1;
    const EVP_CIPHER *cipher = algorithm == 0 ? EVP_chacha20_poly1305() : algorithm == 1 ? EVP_aes_128_gcm() : EVP_aes_256_gcm();
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return -1;
    int written = 0, final = 0, length = encrypt ? (int)size : (int)size - 16;
    int ok = EVP_CipherInit_ex(ctx, cipher, NULL, NULL, NULL, encrypt) == 1
        && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_IVLEN, 12, NULL) == 1
        && EVP_CipherInit_ex(ctx, NULL, NULL, key, nonce, encrypt) == 1;
    if (!encrypt) ok = ok && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16, (unsigned char *)bytes + length) == 1;
    ok = ok && EVP_CipherUpdate(ctx, out, &written, bytes, length) == 1
        && EVP_CipherFinal_ex(ctx, out + written, &final) == 1;
    if (encrypt) ok = ok && EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, out + written + final) == 1;
    EVP_CIPHER_CTX_free(ctx);
    return ok ? written + final + (encrypt ? 16 : 0) : -1;
}
