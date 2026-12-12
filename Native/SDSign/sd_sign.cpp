// SignDeck native signing bridge. Wraps zsign (MIT, github.com/zhlynn/zsign) for iOS:
// no exit()/fork()/popen(), paths come from Swift, and log output is captured and returned.
#include "sd_sign.h"
#include "common.h"
#include "json.h"
#include "openssl.h"
#include "macho.h"
#include "bundle.h"

#include <OpenSSL/pem.h>
#include <OpenSSL/pkcs12.h>
#include <OpenSSL/x509.h>
#include <OpenSSL/x509v3.h>
#include <OpenSSL/err.h>
#include <OpenSSL/evp.h>
#include <OpenSSL/bio.h>
#include <OpenSSL/provider.h>
#include <OpenSSL/sha.h>

#include <mutex>
#include <string>
#include <vector>
#include <ctime>

extern "C" { extern void (*g_sdLogHook)(const char*); }

static std::mutex g_signMutex;
static std::string g_log;

static void sd_capture(const char *s) {
    if (s) g_log.append(s);
    if (g_log.size() > 256 * 1024) g_log.erase(0, g_log.size() - 192 * 1024);
}

static void sd_copy(const std::string &s, char *buf, size_t len) {
    if (!buf || len == 0) return;
    size_t n = s.size() < len - 1 ? s.size() : len - 1;
    memcpy(buf, s.data(), n);
    buf[n] = 0;
}

static std::string sd_ssl_errors() {
    std::string out;
    unsigned long e;
    char tmp[256];
    while ((e = ERR_get_error()) != 0) {
        ERR_error_string_n(e, tmp, sizeof(tmp));
        if (!out.empty()) out += "; ";
        out += tmp;
    }
    return out;
}

static bool sd_is_set(const char *s) { return s && s[0]; }

extern "C" const char *sd_zsign_version(void) {
#ifdef ZSIGN_VERSION_STR
    return ZSIGN_VERSION_STR;
#else
    return "1.1.3";
#endif
}

extern "C" int sd_sign_bundle(const SDSignOptions *o, char *logBuf, size_t logLen) {
    std::lock_guard<std::mutex> lock(g_signMutex);
    g_log.clear();
    g_sdLogHook = sd_capture;
    ZLog::SetLogLever(ZLog::E_INFO);

    bool ok = false;
    do {
        if (!o || !sd_is_set(o->payloadParent)) { g_log += ">>> Missing bundle folder\n"; break; }
        if (!o->adhoc && (!sd_is_set(o->keyPath) || !sd_is_set(o->provisionPath))) {
            g_log += ">>> A certificate (.p12) and provisioning profile are required\n";
            break;
        }

        std::vector<std::string> dylibs;
        for (int i = 0; i < o->dylibCount; i++) {
            if (!sd_is_set(o->dylibPaths[i])) continue;
            ZMachO check;
            if (!check.Init(o->dylibPaths[i])) {
                g_log += std::string(">>> Not a valid Mach-O dylib: ") + o->dylibPaths[i] + "\n";
                check.Free();
                dylibs.clear();
                break;
            }
            check.Free();
            dylibs.push_back(o->dylibPaths[i]);
        }
        if ((int)dylibs.size() != o->dylibCount && o->dylibCount > 0) break;

        // Extra load commands (embedded .framework binaries) go into the main executable first,
        // so zsign signs the patched binary.
        if (o->loadPathCount > 0) {
            if (!sd_is_set(o->mainExecutable)) { g_log += ">>> Main executable path missing\n"; break; }
            ZMachO exe;
            if (!exe.Init(o->mainExecutable)) { g_log += ">>> Can't open the main executable\n"; break; }
            bool injected = true;
            for (int i = 0; i < o->loadPathCount; i++) {
                if (!sd_is_set(o->loadPaths[i])) continue;
                if (!exe.InjectDylib(o->weakInject != 0, o->loadPaths[i])) { injected = false; break; }
            }
            exe.Free();
            if (!injected) { g_log += ">>> Framework load command injection failed\n"; break; }
        }

        ZSignAsset asset;
        std::string cert = sd_is_set(o->certPath) ? o->certPath : "";
        std::string ent = sd_is_set(o->entitlementsPath) ? o->entitlementsPath : "";
        std::string pw = o->password ? o->password : "";
        std::string key = sd_is_set(o->keyPath) ? o->keyPath : "";
        std::string prov = sd_is_set(o->provisionPath) ? o->provisionPath : "";
        if (!asset.Init(cert, key, prov, ent, pw, o->adhoc != 0, true, false)) {
            std::string e = sd_ssl_errors();
            if (!e.empty()) g_log += ">>> OpenSSL: " + e + "\n";
            break;
        }

        ZBundle bundle;
        bundle.m_bEnableDocuments = false;
        bundle.m_bRemoveExtensions = false;
        bundle.m_bRemoveWatchApp = false;
        bundle.m_bRemoveUISupportedDevices = false;
        bundle.m_bInjectExtensions = o->injectExtensions != 0;
        std::vector<std::string> removeNames;
        ok = bundle.SignFolder(&asset, o->payloadParent, "", "", "", dylibs, removeNames,
                               true, o->weakInject != 0, false, false);
        if (!ok) {
            std::string e = sd_ssl_errors();
            if (!e.empty()) g_log += ">>> OpenSSL: " + e + "\n";
        }
    } while (0);

    g_sdLogHook = 0;
    sd_copy(g_log, logBuf, logLen);
    return ok ? 1 : 0;
}

static bool sd_write_file(const char *path, const unsigned char *data, int len) {
    FILE *f = fopen(path, "wb");
    if (!f) return false;
    bool ok = fwrite(data, 1, (size_t)len, f) == (size_t)len;
    fclose(f);
    return ok;
}

extern "C" int sd_p12_extract(const char *p12Path, const char *password,
                              const char *outKeyDer, const char *outCertDer,
                              char *errBuf, size_t errLen) {
    ERR_clear_error();
    OSSL_PROVIDER_load(NULL, "legacy");
    OSSL_PROVIDER_load(NULL, "default");
    BIO *bio = BIO_new_file(p12Path, "rb");
    if (!bio) { sd_copy("Can't open the .p12 file", errBuf, errLen); return 0; }
    PKCS12 *p12 = d2i_PKCS12_bio(bio, NULL);
    BIO_free(bio);
    if (!p12) { sd_copy("Not a valid .p12 file: " + sd_ssl_errors(), errBuf, errLen); return 0; }
    EVP_PKEY *pkey = NULL;
    X509 *cert = NULL;
    STACK_OF(X509) *ca = NULL;
    int rc = PKCS12_parse(p12, password ? password : "", &pkey, &cert, &ca);
    PKCS12_free(p12);
    if (!rc || !pkey || !cert) {
        std::string e = sd_ssl_errors();
        sd_copy("Wrong password or unsupported .p12" + (e.empty() ? std::string() : (": " + e)), errBuf, errLen);
        if (pkey) EVP_PKEY_free(pkey);
        if (cert) X509_free(cert);
        if (ca) sk_X509_pop_free(ca, X509_free);
        return 0;
    }
    unsigned char *kder = NULL, *cder = NULL;
    int klen = i2d_PrivateKey(pkey, &kder);
    int clen = i2d_X509(cert, &cder);
    bool ok = klen > 0 && clen > 0 && sd_write_file(outKeyDer, kder, klen) && sd_write_file(outCertDer, cder, clen);
    if (kder) OPENSSL_free(kder);
    if (cder) OPENSSL_free(cder);
    EVP_PKEY_free(pkey);
    X509_free(cert);
    if (ca) sk_X509_pop_free(ca, X509_free);
    if (!ok) sd_copy("Couldn't write the extracted key", errBuf, errLen);
    return ok ? 1 : 0;
}

static std::string sd_json_escape(const std::string &s) {
    std::string o;
    for (char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += c; }
        else if ((unsigned char)c < 0x20) { char t[8]; snprintf(t, sizeof(t), "\\u%04x", c); o += t; }
        else o += c;
    }
    return o;
}

static std::string sd_name_entry(X509_NAME *name, int nid) {
    int idx = X509_NAME_get_index_by_NID(name, nid, -1);
    if (idx < 0) return "";
    X509_NAME_ENTRY *e = X509_NAME_get_entry(name, idx);
    ASN1_STRING *d = X509_NAME_ENTRY_get_data(e);
    unsigned char *utf8 = NULL;
    int n = ASN1_STRING_to_UTF8(&utf8, d);
    if (n < 0) return "";
    std::string s((char *)utf8, (size_t)n);
    OPENSSL_free(utf8);
    return s;
}

static long long sd_asn1_time(const ASN1_TIME *t) {
    struct tm tmv;
    memset(&tmv, 0, sizeof(tmv));
    if (!t || ASN1_TIME_to_tm(t, &tmv) != 1) return 0;
    return (long long)timegm(&tmv);
}

extern "C" int sd_cert_info(const uint8_t *der, size_t derLen, char *jsonBuf, size_t jsonLen) {
    const unsigned char *p = der;
    X509 *cert = d2i_X509(NULL, &p, (long)derLen);
    if (!cert) return 0;
    X509_NAME *subj = X509_get_subject_name(cert);
    std::string cn = sd_name_entry(subj, NID_commonName);
    std::string ou = sd_name_entry(subj, NID_organizationalUnitName);
    std::string org = sd_name_entry(subj, NID_organizationName);
    std::string serial;
    BIGNUM *bn = ASN1_INTEGER_to_BN(X509_get_serialNumber(cert), NULL);
    if (bn) { char *hex = BN_bn2hex(bn); if (hex) { serial = hex; OPENSSL_free(hex); } BN_free(bn); }
    unsigned char md[SHA_DIGEST_LENGTH];
    SHA1(der, derLen, md);
    char sha[SHA_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < SHA_DIGEST_LENGTH; i++) snprintf(sha + i * 2, 3, "%02X", md[i]);
    char nums[96];
    snprintf(nums, sizeof(nums), "\"notBefore\":%lld,\"notAfter\":%lld",
             sd_asn1_time(X509_get0_notBefore(cert)), sd_asn1_time(X509_get0_notAfter(cert)));
    std::string json = "{\"cn\":\"" + sd_json_escape(cn) + "\",\"ou\":\"" + sd_json_escape(ou) +
                       "\",\"o\":\"" + sd_json_escape(org) + "\",\"serial\":\"" + serial +
                       "\",\"sha1\":\"" + sha + "\"," + nums + "}";
    X509_free(cert);
    sd_copy(json, jsonBuf, jsonLen);
    return 1;
}

extern "C" int sd_key_matches_cert(const char *keyPath, const uint8_t *certDer, size_t certLen) {
    const unsigned char *p = certDer;
    X509 *cert = d2i_X509(NULL, &p, (long)certLen);
    if (!cert) return 0;
    EVP_PKEY *pkey = NULL;
    BIO *bio = BIO_new_file(keyPath, "rb");
    if (bio) {
        pkey = PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
        if (!pkey) { BIO_reset(bio); pkey = d2i_PrivateKey_bio(bio, NULL); }
        BIO_free(bio);
    }
    int ok = pkey && X509_check_private_key(cert, pkey) == 1;
    if (pkey) EVP_PKEY_free(pkey);
    X509_free(cert);
    ERR_clear_error();
    return ok ? 1 : 0;
}
