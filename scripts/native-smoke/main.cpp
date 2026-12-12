#include "sd_sign.h"
#include "sd_zip.h"
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#include <fstream>
#include <sstream>
// usage: t unzip ipa dir | zip base root out | sign parent exe p12 pw prov [dylib] | p12 p12 pw key cert | info der
int main(int argc, char** argv) {
  char err[4096] = {0};
  std::string cmd = argv[1];
  if (cmd == "unzip") { int n = sd_unzip(argv[2], argv[3], err, sizeof err); printf("entries=%d %s\n", n, err); return n < 0; }
  if (cmd == "zip") { int n = sd_zip_dir(argv[2], argv[3], argv[4], 6, err, sizeof err); printf("entries=%d %s\n", n, err); return n < 0; }
  if (cmd == "p12") { int ok = sd_p12_extract(argv[2], argv[3], argv[4], argv[5], err, sizeof err); printf("ok=%d %s\n", ok, err); return !ok; }
  if (cmd == "info") { std::ifstream f(argv[2], std::ios::binary); std::stringstream ss; ss << f.rdbuf(); std::string d = ss.str();
    char js[2048]; int ok = sd_cert_info((const uint8_t*)d.data(), d.size(), js, sizeof js); printf("ok=%d %s\n", ok, js);
    if (argc > 3) printf("match=%d\n", sd_key_matches_cert(argv[3], (const uint8_t*)d.data(), d.size())); return !ok; }
  if (cmd == "sign") {
    static char log[1 << 16];
    std::vector<const char*> dylibs, loads;
    for (int i = 7; i < argc; i++) { if (strncmp(argv[i], "@", 1) == 0) loads.push_back(argv[i]); else dylibs.push_back(argv[i]); }
    SDSignOptions o; memset(&o, 0, sizeof o);
    o.payloadParent = argv[2]; o.mainExecutable = argv[3]; o.keyPath = argv[4]; o.password = argv[5]; o.provisionPath = argv[6];
    o.certPath = ""; o.entitlementsPath = "";
    o.dylibPaths = dylibs.data(); o.dylibCount = (int)dylibs.size(); o.loadPaths = loads.data(); o.loadPathCount = (int)loads.size();
    int ok = sd_sign_bundle(&o, log, sizeof log); printf("ok=%d\n%s\n", ok, log); return !ok; }
  return 2;
}
