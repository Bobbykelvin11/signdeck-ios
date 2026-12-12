#!/bin/bash
# Builds SignDeck's native signing layer (zsign + sd_sign + minizip) for the host with system OpenSSL,
# makes a throwaway test CA, certificate, .p12 and .mobileprovision, then signs a copy of an app.
# Usage: run.sh <path-to.app> <openssl-include-dir> <openssl-lib-dir>
set -euo pipefail
APP="$1"; OSSL_INC="$2"; OSSL_LIB="$3"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d)"; cd "$W"
mkdir -p shim obj
ln -sfn "$OSSL_INC/openssl" shim/OpenSSL
CC=cc; CXX=c++
for f in "$ROOT"/Shared/CMiniZip/*.c; do $CC -c -O1 -w -I"$ROOT/Shared/CMiniZip" -I"$ROOT/Shared/CMiniZip/include" "$f" -o "obj/c_$(basename "$f").o"; done
for f in "$ROOT"/Native/zsign/*.cpp "$ROOT"/Native/zsign/common/*.cpp "$ROOT"/Native/SDSign/sd_sign.cpp "$ROOT"/scripts/native-smoke/main.cpp; do
  $CXX -std=c++17 -c -O1 -w -DZSIGN_NO_POPEN -I"$W/shim" -I"$OSSL_INC" -I"$ROOT/Native/zsign" -I"$ROOT/Native/zsign/common" -I"$ROOT/Native/SDSign" -I"$ROOT/Shared/CMiniZip" -I"$ROOT/Shared/CMiniZip/include" "$f" -o "obj/x_$(basename "$f").o"
done
$CXX obj/*.o -o sdtool -L"$OSSL_LIB" -lssl -lcrypto -lz
echo "native layer built"

openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.pem -days 30 -subj "/CN=SignDeck Test CA/O=Test" 2>/dev/null
openssl req -new -newkey rsa:2048 -nodes -keyout key.pem -out leaf.csr -subj "/CN=Apple Development: SignDeck Test (ABCDE12345)/OU=TEAMID1234/O=SignDeck Test/C=US" 2>/dev/null
printf "keyUsage=critical,digitalSignature\nextendedKeyUsage=codeSigning\n" > ext.cnf
openssl x509 -req -in leaf.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 30 -extfile ext.cnf -out cert.pem 2>/dev/null
openssl x509 -in cert.pem -outform DER -out cert.der
openssl pkcs12 -export -inkey key.pem -in cert.pem -certfile ca.pem -out test.p12 -passout pass:secret
python3 - <<'PY'
import plistlib, datetime
cert = open("cert.der", "rb").read()
p = {
  "Name": "SignDeck Smoke Test", "UUID": "0000-SMOKE", "AppIDName": "Wildcard",
  "TeamIdentifier": ["TEAMID1234"], "TeamName": "SignDeck Test",
  "CreationDate": datetime.datetime(2026, 12, 1), "ExpirationDate": datetime.datetime(2030, 1, 1),
  "ProvisionedDevices": ["00008101-000000000000001E"], "DeveloperCertificates": [cert],
  "Entitlements": {"application-identifier": "TEAMID1234.*", "com.apple.developer.team-identifier": "TEAMID1234",
                   "get-task-allow": True, "keychain-access-groups": ["TEAMID1234.*"]},
}
open("prof.plist", "wb").write(plistlib.dumps(p))
PY
openssl cms -sign -nodetach -binary -outform DER -in prof.plist -signer cert.pem -inkey key.pem -out test.mobileprovision

./sdtool p12 test.p12 secret k.der c.der
if ./sdtool p12 test.p12 wrong k2.der c2.der; then echo "wrong password accepted"; exit 1; fi
./sdtool info c.der k.der

mkdir -p bundle/Payload
cp -R "$APP" bundle/Payload/
NAME="$(basename "$APP" .app)"
EXE="$PWD/bundle/Payload/$NAME.app/$NAME"
./sdtool sign "$PWD/bundle" "$EXE" test.p12 secret test.mobileprovision @executable_path/Frameworks/Smoke.framework/Smoke | tail -15
test -f "bundle/Payload/$NAME.app/_CodeSignature/CodeResources"
test -f "bundle/Payload/$NAME.app/embedded.mobileprovision"
./sdtool zip "$PWD/bundle" Payload "$PWD/signed.ipa"
./sdtool unzip signed.ipa re
cmp "$EXE" "re/Payload/$NAME.app/$NAME" && echo "zip round trip OK"
if command -v codesign >/dev/null; then
  codesign -dvvv "re/Payload/$NAME.app" > cs.txt 2>&1 || true
  grep -E "Identifier|TeamIdentifier|Authority|CodeDirectory|Format" cs.txt || true
  grep -q "TeamIdentifier=TEAMID1234" cs.txt
  grep -q "Authority=Apple Development: SignDeck Test" cs.txt
  otool -L "re/Payload/$NAME.app/$NAME" | grep -q "Smoke.framework/Smoke"
  echo "codesign reads the zsign signature correctly; injected load command present"
fi
echo "NATIVE SMOKE TEST PASSED"
