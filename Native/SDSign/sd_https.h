// SignDeck on-device install server: a private local CA + loopback certificate, and a tiny
// HTTP/HTTPS file server bound to 127.0.0.1 (OpenSSL). Used for itms-services installs.
#ifndef SD_HTTPS_H
#define SD_HTTPS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Makes sure dir holds a valid local CA (ca.key, ca.pem, ca.der) and a loopback server
/// certificate (leaf.key, leaf.pem; SAN 127.0.0.1 + localhost; 397 days).
/// The CA is kept for years so the user only trusts it once. The leaf is renewed automatically
/// when it has fewer than minLeafDays days left (or is missing/invalid).
/// *renewed is set to 1 when the leaf was (re)created, 2 when the CA was (re)created too.
/// Returns 1 on success.
int sd_tls_ensure(const char *dir, int minLeafDays, int *renewed, char *err, size_t errLen);

/// Days left on dir/leaf.pem (negative when expired or unreadable).
int sd_tls_leaf_days_left(const char *dir);

typedef struct SDHttpServer SDHttpServer;

/// Starts a server on 127.0.0.1. With certPem + keyPem it speaks TLS (HTTPS); with NULL it is plain HTTP.
/// port 0 picks a free port. Returns NULL on failure (message in err).
SDHttpServer *sd_http_start(const char *certPem, const char *keyPem, int port, char *err, size_t errLen);
int sd_http_port(SDHttpServer *s);
/// Serves a file (streamed, Range supported) at path.
int sd_http_add_file(SDHttpServer *s, const char *path, const char *filePath, const char *contentType);
/// Serves bytes held in memory at path.
int sd_http_add_data(SDHttpServer *s, const char *path, const uint8_t *data, size_t len, const char *contentType);
/// Body bytes sent for path so far (all requests), and how many requests asked for it.
int64_t sd_http_bytes_sent(SDHttpServer *s, const char *path);
int sd_http_hits(SDHttpServer *s, const char *path);
/// TLS handshakes that failed (for example a client that doesn't trust the CA yet).
int sd_http_failed_handshakes(SDHttpServer *s);
/// Stops the server and frees it.
void sd_http_stop(SDHttpServer *s);

#ifdef __cplusplus
}
#endif
#endif
