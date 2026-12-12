// Real end-to-end test of SignDeck's local install server:
// local CA + loopback cert, TLS handshake verification against that CA, manifest + IPA over HTTPS,
// Range, HEAD, 404, plain HTTP trust-profile route, untrusted-client rejection and leaf auto-renewal.
#include "sd_https.h"

#include <OpenSSL/ssl.h>
#include <OpenSSL/err.h>
#include <OpenSSL/x509v3.h>
#include <OpenSSL/sha.h>

#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

static int failures = 0;
static int checks = 0;
#define CHECK(cond, msg) do { checks++; if (!(cond)) { failures++; printf("FAIL: %s (line %d)\n", msg, __LINE__); } else { printf("ok:   %s\n", msg); } } while (0)

struct Response { int status = 0; std::string headers; std::string body; bool tlsOK = false; std::string tlsError; long verify = -1; };

static Response fetch(int port, const std::string &method, const std::string &path, const std::string &extra, bool tls, const char *caPath) {
    Response out;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a; memset(&a, 0, sizeof a);
    a.sin_family = AF_INET; a.sin_port = htons((uint16_t)port); inet_pton(AF_INET, "127.0.0.1", &a.sin_addr);
    if (connect(fd, (struct sockaddr *)&a, sizeof a) != 0) { close(fd); out.tlsError = "connect failed"; return out; }
    SSL_CTX *ctx = nullptr; SSL *ssl = nullptr;
    if (tls) {
        ctx = SSL_CTX_new(TLS_client_method());
        if (caPath) SSL_CTX_load_verify_locations(ctx, caPath, nullptr);
        SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, nullptr);
        ssl = SSL_new(ctx);
        X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), "127.0.0.1");
        SSL_set_fd(ssl, fd);
        if (SSL_connect(ssl) != 1) {
            out.verify = SSL_get_verify_result(ssl);
            out.tlsError = X509_verify_cert_error_string(out.verify);
            SSL_free(ssl); SSL_CTX_free(ctx); close(fd);
            return out;
        }
        out.verify = SSL_get_verify_result(ssl);
        out.tlsOK = (out.verify == X509_V_OK);
    }
    std::string req = method + " " + path + " HTTP/1.1\r\nHost: 127.0.0.1\r\n" + extra + "Connection: close\r\n\r\n";
    if (tls) SSL_write(ssl, req.data(), (int)req.size()); else send(fd, req.data(), req.size(), 0);
    std::string all; char buf[65536];
    for (;;) {
        int r = tls ? SSL_read(ssl, buf, sizeof buf) : (int)recv(fd, buf, sizeof buf, 0);
        if (r <= 0) break;
        all.append(buf, (size_t)r);
    }
    if (ssl) { SSL_free(ssl); SSL_CTX_free(ctx); }
    close(fd);
    size_t sep = all.find("\r\n\r\n");
    if (sep != std::string::npos) { out.headers = all.substr(0, sep); out.body = all.substr(sep + 4); }
    if (all.size() > 12) out.status = atoi(all.c_str() + 9);
    return out;
}

static std::string sha(const std::string &d) {
    unsigned char h[32]; SHA256((const unsigned char *)d.data(), d.size(), h);
    char x[65]; for (int i = 0; i < 32; i++) snprintf(x + i * 2, 3, "%02x", h[i]);
    return x;
}

static std::string slurp(const std::string &p) { std::ifstream f(p, std::ios::binary); return std::string((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>()); }

int main(int argc, char **argv) {
    std::string dir = argc > 1 ? argv[1] : "/tmp/sdhttps";
    system(("rm -rf '" + dir + "' && mkdir -p '" + dir + "'").c_str());
    char err[512] = {0};
    int renewed = -1;

    CHECK(sd_tls_ensure(dir.c_str(), 30, &renewed, err, sizeof err) == 1, "creates the local CA and loopback certificate");
    CHECK(renewed == 2, "first run creates CA + leaf");
    std::string caBefore = slurp(dir + "/ca.pem");
    CHECK(sd_tls_ensure(dir.c_str(), 30, &renewed, err, sizeof err) == 1 && renewed == 0, "second run keeps the certificates");
    CHECK(sd_tls_leaf_days_left(dir.c_str()) >= 396, "leaf is valid for about 397 days");

    // Build a test .ipa (3 MB of pseudo-random bytes) and a manifest.
    std::string ipa; ipa.resize(3 * 1024 * 1024 + 123);
    unsigned s = 12345; for (auto &c : ipa) { s = s * 1103515245u + 12345u; c = (char)(s >> 16); }

    { std::ofstream f(dir + "/app.ipa", std::ios::binary); f.write(ipa.data(), (std::streamsize)ipa.size()); }
    std::string manifest = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>items</key><array/></dict></plist>";

    SDHttpServer *https = sd_http_start((dir + "/leaf.pem").c_str(), (dir + "/leaf.key").c_str(), 0, err, sizeof err);
    CHECK(https != nullptr, "HTTPS server starts on 127.0.0.1");
    if (!https) { printf("%s\n", err); return 1; }
    int port = sd_http_port(https);
    CHECK(port > 1024, "HTTPS server picked a free port");
    sd_http_add_data(https, "/manifest.plist", (const uint8_t *)manifest.data(), manifest.size(), "text/xml");
    sd_http_add_file(https, "/app.ipa", (dir + "/app.ipa").c_str(), "application/octet-stream");

    std::string ca = dir + "/ca.pem";
    Response m = fetch(port, "GET", "/manifest.plist", "", true, ca.c_str());
    CHECK(m.tlsOK, "TLS handshake verifies against the local CA (hostname/IP 127.0.0.1)");
    CHECK(m.status == 200 && m.body == manifest, "manifest.plist is served over TLS byte-for-byte");
    CHECK(m.headers.find("text/xml") != std::string::npos, "manifest content type is text/xml");

    Response i = fetch(port, "GET", "/app.ipa", "", true, ca.c_str());
    CHECK(i.status == 200 && i.body.size() == ipa.size(), "test .ipa is served over TLS with the right size");
    CHECK(sha(i.body) == sha(ipa), "test .ipa sha256 matches");
    CHECK(sd_http_bytes_sent(https, "/app.ipa") == (int64_t)ipa.size(), "server reports every IPA byte sent");

    Response r = fetch(port, "GET", "/app.ipa", "Range: bytes=1000-1999\r\n", true, ca.c_str());
    CHECK(r.status == 206 && r.body == ipa.substr(1000, 1000), "Range request returns 206 with the right bytes");
    Response h = fetch(port, "HEAD", "/app.ipa", "", true, ca.c_str());
    CHECK(h.status == 200 && h.body.empty() && h.headers.find("Content-Length: 3145851") != std::string::npos, "HEAD returns the size and no body");
    Response nf = fetch(port, "GET", "/nope", "", true, ca.c_str());
    CHECK(nf.status == 404, "unknown path returns 404");

    Response bad = fetch(port, "GET", "/manifest.plist", "", true, nullptr);
    CHECK(!bad.tlsOK && bad.status == 0, "a client that doesn't trust the CA is rejected at the handshake");
    CHECK(sd_http_hits(https, "/manifest.plist") >= 1, "hit counter works");

    // Plain HTTP server for the trust-profile and install redirect page.
    SDHttpServer *http = sd_http_start(nullptr, nullptr, 0, err, sizeof err);
    CHECK(http != nullptr, "HTTP server starts");
    std::string page = "<html>install</html>";
    sd_http_add_data(http, "/install", (const uint8_t *)page.data(), page.size(), "text/html");
    Response p = fetch(sd_http_port(http), "GET", "/install", "", false, nullptr);
    CHECK(p.status == 200 && p.body == page, "plain HTTP route works");
    sd_http_stop(http);

    // Leaf auto-renewal keeps the CA (so the user never has to trust again).
    CHECK(sd_tls_ensure(dir.c_str(), 9999, &renewed, err, sizeof err) == 1 && renewed == 1, "an expiring leaf is renewed automatically");
    CHECK(slurp(dir + "/ca.pem") == caBefore, "renewal keeps the same CA");
    sd_http_stop(https);
    SDHttpServer *https2 = sd_http_start((dir + "/leaf.pem").c_str(), (dir + "/leaf.key").c_str(), 0, err, sizeof err);
    sd_http_add_data(https2, "/manifest.plist", (const uint8_t *)manifest.data(), manifest.size(), "text/xml");
    Response m2 = fetch(sd_http_port(https2), "GET", "/manifest.plist", "", true, ca.c_str());
    CHECK(m2.tlsOK && m2.status == 200, "renewed leaf still verifies against the original CA");
    sd_http_stop(https2);

    printf("\n%d checks, %d failed\n", checks, failures);
    if (failures == 0) printf("HTTPS SERVER TEST PASSED\n");
    return failures == 0 ? 0 : 1;
}
