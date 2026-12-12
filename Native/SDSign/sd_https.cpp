// SignDeck local CA + loopback HTTP(S) file server. Pure C++17 + BSD sockets + OpenSSL.
#include "sd_https.h"

#include <OpenSSL/ssl.h>
#include <OpenSSL/err.h>
#include <OpenSSL/pem.h>
#include <OpenSSL/x509.h>
#include <OpenSSL/x509v3.h>
#include <OpenSSL/rsa.h>
#include <OpenSSL/evp.h>
#include <OpenSSL/bn.h>
#include <OpenSSL/rand.h>

#include <sys/socket.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <poll.h>
#include <signal.h>
#include <fcntl.h>
#include <errno.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace {

void setErr(char *err, size_t n, const std::string &m) {
    if (err && n) { snprintf(err, n, "%s", m.c_str()); }
}

std::string sslError() {
    unsigned long e = ERR_get_error();
    if (!e) return "unknown OpenSSL error";
    char b[256]; ERR_error_string_n(e, b, sizeof b);
    ERR_clear_error();
    return b;
}

struct PKeyDeleter { void operator()(EVP_PKEY *p) const { EVP_PKEY_free(p); } };
struct X509Deleter { void operator()(X509 *p) const { X509_free(p); } };
using PKey = std::unique_ptr<EVP_PKEY, PKeyDeleter>;
using Cert = std::unique_ptr<X509, X509Deleter>;

PKey newRSAKey() {
    EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nullptr);
    if (!c) return nullptr;
    EVP_PKEY *k = nullptr;
    bool ok = EVP_PKEY_keygen_init(c) > 0 && EVP_PKEY_CTX_set_rsa_keygen_bits(c, 2048) > 0 && EVP_PKEY_keygen(c, &k) > 0;
    EVP_PKEY_CTX_free(c);
    return ok ? PKey(k) : nullptr;
}

bool addExt(X509 *cert, X509 *issuer, int nid, const char *value) {
    X509V3_CTX ctx;
    X509V3_set_ctx_nodb(&ctx);
    X509V3_set_ctx(&ctx, issuer, cert, nullptr, nullptr, 0);
    X509_EXTENSION *ex = X509V3_EXT_conf_nid(nullptr, &ctx, nid, value);
    if (!ex) return false;
    bool ok = X509_add_ext(cert, ex, -1) == 1;
    X509_EXTENSION_free(ex);
    return ok;
}

bool setSerial(X509 *c) {
    unsigned char r[16];
    if (RAND_bytes(r, sizeof r) != 1) return false;
    r[0] &= 0x7f;
    BIGNUM *bn = BN_bin2bn(r, sizeof r, nullptr);
    bool ok = bn && BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(c));
    BN_free(bn);
    return ok;
}

bool writePEMKey(const std::string &path, EVP_PKEY *k) {
    FILE *f = fopen(path.c_str(), "wb");
    if (!f) return false;
    bool ok = PEM_write_PrivateKey(f, k, nullptr, nullptr, 0, nullptr, nullptr) == 1;
    fclose(f);
    return ok;
}

bool writePEMCert(const std::string &path, X509 *c) {
    FILE *f = fopen(path.c_str(), "wb");
    if (!f) return false;
    bool ok = PEM_write_X509(f, c) == 1;
    fclose(f);
    return ok;
}

bool writeDERCert(const std::string &path, X509 *c) {
    FILE *f = fopen(path.c_str(), "wb");
    if (!f) return false;
    bool ok = i2d_X509_fp(f, c) == 1;
    fclose(f);
    return ok;
}

Cert readCert(const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) return nullptr;
    X509 *c = PEM_read_X509(f, nullptr, nullptr, nullptr);
    fclose(f);
    return Cert(c);
}

PKey readKey(const std::string &path) {
    FILE *f = fopen(path.c_str(), "rb");
    if (!f) return nullptr;
    EVP_PKEY *k = PEM_read_PrivateKey(f, nullptr, nullptr, nullptr);
    fclose(f);
    return PKey(k);
}

int daysLeft(X509 *c) {
    int days = 0, secs = 0;
    if (!ASN1_TIME_diff(&days, &secs, nullptr, X509_get0_notAfter(c))) return -1;
    if (days == 0 && secs < 0) return -1;
    return days;
}

bool makeCA(const std::string &dir, std::string &error) {
    PKey key = newRSAKey();
    if (!key) { error = "CA key: " + sslError(); return false; }
    Cert c(X509_new());
    X509_set_version(c.get(), 2);
    if (!setSerial(c.get())) { error = "serial"; return false; }
    X509_gmtime_adj(X509_getm_notBefore(c.get()), -3600);
    X509_gmtime_adj(X509_getm_notAfter(c.get()), 60L * 60 * 24 * 3650);
    X509_set_pubkey(c.get(), key.get());
    unsigned char r[3];
    RAND_bytes(r, sizeof r);
    char cn[80];
    snprintf(cn, sizeof cn, "SignDeck Local CA %02X%02X%02X", r[0], r[1], r[2]);
    X509_NAME *name = X509_get_subject_name(c.get());
    X509_NAME_add_entry_by_txt(name, "O", MBSTRING_ASC, (const unsigned char *)"SignDeck", -1, -1, 0);
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)cn, -1, -1, 0);
    X509_set_issuer_name(c.get(), name);
    if (!addExt(c.get(), c.get(), NID_basic_constraints, "critical,CA:TRUE,pathlen:0") ||
        !addExt(c.get(), c.get(), NID_key_usage, "critical,keyCertSign,cRLSign") ||
        !addExt(c.get(), c.get(), NID_subject_key_identifier, "hash")) { error = "CA extensions: " + sslError(); return false; }
    if (!X509_sign(c.get(), key.get(), EVP_sha256())) { error = "CA sign: " + sslError(); return false; }
    if (!writePEMKey(dir + "/ca.key", key.get()) || !writePEMCert(dir + "/ca.pem", c.get()) || !writeDERCert(dir + "/ca.der", c.get())) {
        error = "can't write CA files"; return false;
    }
    chmod((dir + "/ca.key").c_str(), 0600);
    return true;
}

bool makeLeaf(const std::string &dir, std::string &error) {
    Cert ca = readCert(dir + "/ca.pem");
    PKey caKey = readKey(dir + "/ca.key");
    if (!ca || !caKey) { error = "can't read the CA"; return false; }
    PKey key = newRSAKey();
    if (!key) { error = "leaf key: " + sslError(); return false; }
    Cert c(X509_new());
    X509_set_version(c.get(), 2);
    if (!setSerial(c.get())) { error = "serial"; return false; }
    X509_gmtime_adj(X509_getm_notBefore(c.get()), -3600);
    X509_gmtime_adj(X509_getm_notAfter(c.get()), 60L * 60 * 24 * 397);
    X509_set_pubkey(c.get(), key.get());
    X509_NAME *name = X509_get_subject_name(c.get());
    X509_NAME_add_entry_by_txt(name, "O", MBSTRING_ASC, (const unsigned char *)"SignDeck", -1, -1, 0);
    X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_ASC, (const unsigned char *)"127.0.0.1", -1, -1, 0);
    X509_set_issuer_name(c.get(), X509_get_subject_name(ca.get()));
    if (!addExt(c.get(), ca.get(), NID_basic_constraints, "critical,CA:FALSE") ||
        !addExt(c.get(), ca.get(), NID_key_usage, "critical,digitalSignature,keyEncipherment") ||
        !addExt(c.get(), ca.get(), NID_ext_key_usage, "serverAuth") ||
        !addExt(c.get(), ca.get(), NID_subject_alt_name, "IP:127.0.0.1,DNS:localhost") ||
        !addExt(c.get(), ca.get(), NID_subject_key_identifier, "hash") ||
        !addExt(c.get(), ca.get(), NID_authority_key_identifier, "keyid")) { error = "leaf extensions: " + sslError(); return false; }
    if (!X509_sign(c.get(), caKey.get(), EVP_sha256())) { error = "leaf sign: " + sslError(); return false; }
    if (!writePEMKey(dir + "/leaf.key", key.get()) || !writePEMCert(dir + "/leaf.pem", c.get())) { error = "can't write leaf files"; return false; }
    chmod((dir + "/leaf.key").c_str(), 0600);
    return true;
}

bool leafGood(const std::string &dir, int minDays) {
    Cert leaf = readCert(dir + "/leaf.pem");
    Cert ca = readCert(dir + "/ca.pem");
    PKey key = readKey(dir + "/leaf.key");
    if (!leaf || !ca || !key) return false;
    if (daysLeft(leaf.get()) < minDays) return false;
    if (X509_check_private_key(leaf.get(), key.get()) != 1) return false;
    if (X509_check_issued(ca.get(), leaf.get()) != X509_V_OK) return false;
    return X509_check_ip_asc(leaf.get(), "127.0.0.1", 0) == 1;
}

bool caGood(const std::string &dir) {
    Cert ca = readCert(dir + "/ca.pem");
    PKey key = readKey(dir + "/ca.key");
    if (!ca || !key) return false;
    if (X509_check_private_key(ca.get(), key.get()) != 1) return false;
    if (access((dir + "/ca.der").c_str(), R_OK) != 0) return false;
    return daysLeft(ca.get()) >= 30;
}

// ---------------------------------------------------------------- server

struct Route {
    std::string type;
    std::string file;
    std::vector<uint8_t> data;
    bool isFile = false;
    std::shared_ptr<std::atomic<int64_t>> bytes = std::make_shared<std::atomic<int64_t>>(0);
    std::shared_ptr<std::atomic<int>> hits = std::make_shared<std::atomic<int>>(0);
};

} // namespace

struct SDHttpServer {
    int listenFd = -1;
    int port = 0;
    SSL_CTX *ctx = nullptr;
    std::atomic<bool> stopping{false};
    std::atomic<int> failedHandshakes{0};
    std::thread acceptThread;
    std::mutex mu;
    std::map<std::string, Route> routes;
    std::set<int> clients;
    int active = 0;
    std::condition_variable cv;

    bool lookup(const std::string &p, Route &out) {
        std::lock_guard<std::mutex> l(mu);
        auto it = routes.find(p);
        if (it == routes.end()) return false;
        out = it->second;
        return true;
    }
};

namespace {

struct Conn {
    int fd;
    SSL *ssl;
    bool write(const void *p, size_t n) {
        const char *c = (const char *)p;
        while (n > 0) {
            if (ssl) {
                int w = SSL_write(ssl, c, (int)(n > 1 << 20 ? 1 << 20 : n));
                if (w <= 0) return false;
                c += w; n -= (size_t)w;
            } else {
                ssize_t w = ::send(fd, c, n, 0);
                if (w < 0 && errno == EINTR) continue;
                if (w <= 0) return false;
                c += w; n -= (size_t)w;
            }
        }
        return true;
    }
    int read(void *p, size_t n) {
        if (ssl) return SSL_read(ssl, p, (int)n);
        ssize_t r;
        do { r = ::recv(fd, p, n, 0); } while (r < 0 && errno == EINTR);
        return (int)r;
    }
};

void respondSimple(Conn &c, const char *status, const std::string &body) {
    char h[256];
    int n = snprintf(h, sizeof h, "HTTP/1.1 %s\r\nContent-Type: text/plain\r\nContent-Length: %zu\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n", status, body.size());
    c.write(h, (size_t)n);
    c.write(body.data(), body.size());
}

bool parseRange(const std::string &hdr, int64_t total, int64_t &from, int64_t &to) {
    size_t p = hdr.find("bytes=");
    if (p == std::string::npos) return false;
    const char *s = hdr.c_str() + p + 6;
    char *e = nullptr;
    long long a = -1, b = -1;
    if (*s == '-') { long long suffix = strtoll(s + 1, &e, 10); if (suffix <= 0) return false; a = total - suffix; if (a < 0) a = 0; b = total - 1; }
    else {
        a = strtoll(s, &e, 10);
        if (!e || *e != '-') return false;
        s = e + 1;
        b = (*s >= '0' && *s <= '9') ? strtoll(s, &e, 10) : total - 1;
    }
    if (a < 0 || a >= total) return false;
    if (b >= total) b = total - 1;
    if (b < a) return false;
    from = a; to = b;
    return true;
}

void handleRequest(SDHttpServer *srv, Conn &c) {
    std::string req;
    char buf[2048];
    while (req.find("\r\n\r\n") == std::string::npos && req.size() < 16384) {
        int r = c.read(buf, sizeof buf);
        if (r <= 0) return;
        req.append(buf, (size_t)r);
    }
    size_t eol = req.find("\r\n");
    std::string line = req.substr(0, eol);
    size_t s1 = line.find(' '), s2 = line.find(' ', s1 + 1);
    if (s1 == std::string::npos || s2 == std::string::npos) { respondSimple(c, "400 Bad Request", "Bad request"); return; }
    std::string method = line.substr(0, s1);
    std::string path = line.substr(s1 + 1, s2 - s1 - 1);
    size_t q = path.find('?');
    if (q != std::string::npos) path = path.substr(0, q);
    if (method != "GET" && method != "HEAD") { respondSimple(c, "405 Method Not Allowed", "Method not allowed"); return; }
    std::string rangeHeader;
    {
        std::string lower = req;
        for (auto &ch : lower) ch = (char)tolower((unsigned char)ch);
        size_t rp = lower.find("\r\nrange:");
        if (rp != std::string::npos) {
            size_t end = req.find("\r\n", rp + 2);
            rangeHeader = req.substr(rp + 8, end - rp - 8);
        }
    }
    Route r;
    if (!srv->lookup(path, r)) { respondSimple(c, "404 Not Found", "Not found"); return; }
    r.hits->fetch_add(1);

    FILE *f = nullptr;
    int64_t total = 0;
    if (r.isFile) {
        f = fopen(r.file.c_str(), "rb");
        if (!f) { respondSimple(c, "404 Not Found", "File missing"); return; }
        fseeko(f, 0, SEEK_END);
        total = (int64_t)ftello(f);
        fseeko(f, 0, SEEK_SET);
    } else {
        total = (int64_t)r.data.size();
    }
    int64_t from = 0, to = total - 1;
    bool partial = !rangeHeader.empty() && total > 0 && parseRange(rangeHeader, total, from, to);
    int64_t len = total == 0 ? 0 : to - from + 1;
    char h[512];
    int n;
    if (partial) {
        n = snprintf(h, sizeof h, "HTTP/1.1 206 Partial Content\r\nContent-Type: %s\r\nContent-Length: %lld\r\nContent-Range: bytes %lld-%lld/%lld\r\nAccept-Ranges: bytes\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
                     r.type.c_str(), (long long)len, (long long)from, (long long)to, (long long)total);
    } else {
        n = snprintf(h, sizeof h, "HTTP/1.1 200 OK\r\nContent-Type: %s\r\nContent-Length: %lld\r\nAccept-Ranges: bytes\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",
                     r.type.c_str(), (long long)len);
    }
    bool ok = c.write(h, (size_t)n);
    if (ok && method == "GET" && len > 0) {
        if (f) {
            fseeko(f, (off_t)from, SEEK_SET);
            std::vector<char> chunk(256 * 1024);
            int64_t left = len;
            while (ok && left > 0) {
                size_t want = (size_t)(left < (int64_t)chunk.size() ? left : (int64_t)chunk.size());
                size_t got = fread(chunk.data(), 1, want, f);
                if (got == 0) break;
                ok = c.write(chunk.data(), got);
                if (ok) { r.bytes->fetch_add((int64_t)got); left -= (int64_t)got; }
            }
        } else {
            ok = c.write(r.data.data() + from, (size_t)len);
            if (ok) r.bytes->fetch_add(len);
        }
    }
    if (f) fclose(f);
}

void serveClient(SDHttpServer *srv, int fd) {
    struct timeval tv; tv.tv_sec = 60; tv.tv_usec = 0;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
#ifdef SO_NOSIGPIPE
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
    SSL *ssl = nullptr;
    bool ok = true;
    if (srv->ctx) {
        ssl = SSL_new(srv->ctx);
        SSL_set_fd(ssl, fd);
        if (SSL_accept(ssl) <= 0) { srv->failedHandshakes++; ERR_clear_error(); ok = false; }
    }
    if (ok) {
        Conn c{fd, ssl};
        handleRequest(srv, c);
        if (ssl) SSL_shutdown(ssl);
    }
    if (ssl) SSL_free(ssl);
    shutdown(fd, SHUT_RDWR);
    close(fd);
    {
        std::lock_guard<std::mutex> l(srv->mu);
        srv->clients.erase(fd);
        srv->active--;
        srv->cv.notify_all();
    }
}

void acceptLoop(SDHttpServer *srv) {
    while (!srv->stopping) {
        struct pollfd p; p.fd = srv->listenFd; p.events = POLLIN; p.revents = 0;
        int pr = poll(&p, 1, 200);
        if (pr <= 0) continue;
        int fd = accept(srv->listenFd, nullptr, nullptr);
        if (fd < 0) continue;
        {
            std::lock_guard<std::mutex> l(srv->mu);
            srv->clients.insert(fd);
            srv->active++;
        }
        std::thread(serveClient, srv, fd).detach();
    }
}

} // namespace

extern "C" {

int sd_tls_ensure(const char *dirC, int minLeafDays, int *renewed, char *err, size_t errLen) {
    std::string dir = dirC ? dirC : "";
    std::string error;
    int state = 0;
    if (!caGood(dir)) {
        if (!makeCA(dir, error)) { setErr(err, errLen, error); return 0; }
        state = 2;
    }
    if (state == 2 || !leafGood(dir, minLeafDays)) {
        if (!makeLeaf(dir, error)) { setErr(err, errLen, error); return 0; }
        if (state == 0) state = 1;
    }
    if (renewed) *renewed = state;
    return 1;
}

int sd_tls_leaf_days_left(const char *dirC) {
    Cert c = readCert(std::string(dirC ? dirC : "") + "/leaf.pem");
    return c ? daysLeft(c.get()) : -1;
}

SDHttpServer *sd_http_start(const char *certPem, const char *keyPem, int port, char *err, size_t errLen) {
    signal(SIGPIPE, SIG_IGN);
    std::unique_ptr<SDHttpServer> s(new SDHttpServer());
    if (certPem && keyPem) {
        s->ctx = SSL_CTX_new(TLS_server_method());
        if (!s->ctx) { setErr(err, errLen, "TLS context: " + sslError()); return nullptr; }
        SSL_CTX_set_min_proto_version(s->ctx, TLS1_2_VERSION);
        if (SSL_CTX_use_certificate_chain_file(s->ctx, certPem) != 1 ||
            SSL_CTX_use_PrivateKey_file(s->ctx, keyPem, SSL_FILETYPE_PEM) != 1 ||
            SSL_CTX_check_private_key(s->ctx) != 1) {
            setErr(err, errLen, "TLS certificate: " + sslError());
            SSL_CTX_free(s->ctx);
            return nullptr;
        }
    }
    s->listenFd = socket(AF_INET, SOCK_STREAM, 0);
    if (s->listenFd < 0) { setErr(err, errLen, "socket failed"); if (s->ctx) SSL_CTX_free(s->ctx); return nullptr; }
    int one = 1;
    setsockopt(s->listenFd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a; memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = htons((uint16_t)port);
    if (bind(s->listenFd, (struct sockaddr *)&a, sizeof a) != 0 || listen(s->listenFd, 16) != 0) {
        setErr(err, errLen, std::string("can't listen on 127.0.0.1: ") + strerror(errno));
        close(s->listenFd);
        if (s->ctx) SSL_CTX_free(s->ctx);
        return nullptr;
    }
    socklen_t al = sizeof a;
    getsockname(s->listenFd, (struct sockaddr *)&a, &al);
    s->port = ntohs(a.sin_port);
    SDHttpServer *raw = s.release();
    raw->acceptThread = std::thread(acceptLoop, raw);
    return raw;
}

int sd_http_port(SDHttpServer *s) { return s ? s->port : 0; }

int sd_http_add_file(SDHttpServer *s, const char *path, const char *filePath, const char *contentType) {
    if (!s || !path || !filePath) return 0;
    Route r; r.type = contentType ? contentType : "application/octet-stream"; r.file = filePath; r.isFile = true;
    std::lock_guard<std::mutex> l(s->mu);
    s->routes[path] = r;
    return 1;
}

int sd_http_add_data(SDHttpServer *s, const char *path, const uint8_t *data, size_t len, const char *contentType) {
    if (!s || !path) return 0;
    Route r; r.type = contentType ? contentType : "application/octet-stream";
    if (data && len) r.data.assign(data, data + len);
    std::lock_guard<std::mutex> l(s->mu);
    s->routes[path] = r;
    return 1;
}

int64_t sd_http_bytes_sent(SDHttpServer *s, const char *path) {
    Route r;
    if (!s || !path || !s->lookup(path, r)) return 0;
    return r.bytes->load();
}

int sd_http_hits(SDHttpServer *s, const char *path) {
    Route r;
    if (!s || !path || !s->lookup(path, r)) return 0;
    return r.hits->load();
}

int sd_http_failed_handshakes(SDHttpServer *s) { return s ? s->failedHandshakes.load() : 0; }

void sd_http_stop(SDHttpServer *s) {
    if (!s) return;
    s->stopping = true;
    if (s->acceptThread.joinable()) s->acceptThread.join();
    close(s->listenFd);
    {
        std::unique_lock<std::mutex> l(s->mu);
        for (int fd : s->clients) shutdown(fd, SHUT_RDWR);
        s->cv.wait_for(l, std::chrono::seconds(5), [&] { return s->active == 0; });
    }
    if (s->ctx) SSL_CTX_free(s->ctx);
    // Detached client threads are gone (or timed out); keep the object alive if one is still running.
    bool idle;
    { std::lock_guard<std::mutex> l(s->mu); idle = (s->active == 0); }
    if (idle) delete s;
}

} // extern "C"
