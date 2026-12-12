// SignDeck native signing bridge (C API over zsign + OpenSSL).
#ifndef SD_SIGN_H
#define SD_SIGN_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    const char *payloadParent;     // folder that contains Payload/<App>.app
    const char *mainExecutable;    // absolute path of the app's main Mach-O (for framework load commands)
    const char *keyPath;           // .p12 file, or a DER/PEM private key
    const char *certPath;          // optional DER/PEM certificate ("" when the p12 carries it)
    const char *password;          // p12 password ("" if none)
    const char *provisionPath;     // .mobileprovision
    const char *entitlementsPath;  // optional entitlements plist ("" = use the profile's)
    const char *const *dylibPaths; // user .dylib files: copied into the bundle and injected (zsign -l)
    int dylibCount;
    const char *const *loadPaths;  // extra LC_LOAD_DYLIB paths (e.g. @executable_path/Frameworks/X.framework/X)
    int loadPathCount;
    int weakInject;                // 1 = LC_LOAD_WEAK_DYLIB
    int injectExtensions;          // 1 = also inject into PlugIns
    int adhoc;                     // 1 = ad-hoc signature (no certificate)
} SDSignOptions;

/// Signs the bundle in place. Returns 1 on success, 0 on failure.
/// The zsign log (errors included) is copied into logBuf.
int sd_sign_bundle(const SDSignOptions *opts, char *logBuf, size_t logLen);

/// Loads a .p12 with OpenSSL and writes the private key and certificate as DER files.
/// Returns 1 on success, 0 on failure (error message in errBuf).
int sd_p12_extract(const char *p12Path, const char *password,
                   const char *outKeyDer, const char *outCertDer,
                   char *errBuf, size_t errLen);

/// Describes a DER certificate as JSON: {"cn","ou","o","serial","notBefore","notAfter","sha1"}.
/// Dates are UNIX seconds. Returns 1 on success.
int sd_cert_info(const uint8_t *der, size_t derLen, char *jsonBuf, size_t jsonLen);

/// Returns 1 if the private key DER/PEM file pairs with the DER certificate.
int sd_key_matches_cert(const char *keyPath, const uint8_t *certDer, size_t certLen);

/// zsign version string.
const char *sd_zsign_version(void);

#ifdef __cplusplus
}
#endif
#endif
