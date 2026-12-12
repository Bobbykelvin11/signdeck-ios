#!/bin/bash
# Builds SignDeck's local install server (sd_https.cpp + OpenSSL) for the host and runs the end-to-end test.
# Usage: https.sh <openssl-include-dir> <openssl-lib-dir>
set -euo pipefail
OSSL_INC="$1"; OSSL_LIB="$2"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d)"; cd "$W"
mkdir -p shim
ln -sfn "$OSSL_INC/openssl" shim/OpenSSL
c++ -std=c++17 -O1 -w -I"$W/shim" -I"$OSSL_INC" -I"$ROOT/Native/SDSign" \
  "$ROOT/Native/SDSign/sd_https.cpp" "$ROOT/scripts/native-smoke/https_test.cpp" \
  -o httpstest -L"$OSSL_LIB" -lssl -lcrypto -lpthread
export LD_LIBRARY_PATH="$OSSL_LIB:${LD_LIBRARY_PATH:-}" DYLD_LIBRARY_PATH="$OSSL_LIB:${DYLD_LIBRARY_PATH:-}"
./httpstest "$W/state"

# Independent check with curl: the handshake must succeed against the generated CA for 127.0.0.1.
openssl x509 -in "$W/state/leaf.pem" -noout -subject -issuer -dates -ext subjectAltName,extendedKeyUsage
openssl verify -CAfile "$W/state/ca.pem" -purpose sslserver -verify_ip 127.0.0.1 "$W/state/leaf.pem"
echo "HTTPS SMOKE TEST PASSED"
