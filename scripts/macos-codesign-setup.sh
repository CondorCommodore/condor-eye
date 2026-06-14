#!/usr/bin/env bash
#
# macos-codesign-setup.sh — create a stable, self-signed code-signing identity
# for Condor Eye so macOS TCC (Screen Recording) grants PERSIST across launches
# and rebuilds.
#
# WHY THIS EXISTS
# ---------------
# A default `cargo tauri build` produces a *linker-signed* ad-hoc binary
# (codesign flags 0x20002). Its Designated Requirement is pinned to the raw
# cdhash with no stable identity, so macOS treats every launch / rebuild as a
# brand-new untrusted app and the Screen Recording permission has to be
# re-granted every single time.
#
# Signing with a real (even self-signed) certificate rewrites the Designated
# Requirement to:
#     identifier "com.condor.condor-eye" and certificate root = H"<cert>"
# which is anchored to the bundle id + cert, NOT the cdhash — so the TCC grant
# survives both relaunches and rebuilds. `tauri.conf.json` →
# bundle.macOS.signingIdentity = "Condor Eye Self-Signed" makes the build use it.
#
# Run this ONCE per machine (idempotent). After running, do a one-time grant in
# System Settings → Privacy & Security → Screen Recording, and it sticks forever.
#
set -euo pipefail

CERT_CN="Condor Eye Self-Signed"
LOGIN_KC="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CERT_CN"; then
  echo "✓ code-signing identity '$CERT_CN' already present — nothing to do"
  security find-identity -v -p codesigning | grep "$CERT_CN"
  exit 0
fi

echo "→ generating self-signed code-signing certificate…"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/cert.conf" <<'EOF'
[ req ]
distinguished_name = dn
x509_extensions = v3
prompt = no
[ dn ]
CN = Condor Eye Self-Signed
O = Condor Eye Local
[ v3 ]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" \
  -days 3650 -config "$tmp/cert.conf" >/dev/null 2>&1

# Apple's Security framework cannot verify OpenSSL 3.x default PKCS12 MAC —
# export with legacy SHA1/3DES algorithms.
openssl pkcs12 -export -legacy \
  -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
  -out "$tmp/cert.p12" -passout pass:condoreye -name "$CERT_CN" >/dev/null 2>&1

echo "→ importing identity (scoped to /usr/bin/codesign)…"
security import "$tmp/cert.p12" -k "$LOGIN_KC" -P condoreye -T /usr/bin/codesign >/dev/null

echo "→ trusting cert for code signing (you may be asked for your macOS password)…"
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KC" "$tmp/cert.pem"

echo
echo "✓ done:"
security find-identity -v -p codesigning | grep "$CERT_CN"
echo
echo "Next:"
echo "  1. cargo tauri build         # now signs with '$CERT_CN'"
echo "  2. tccutil reset ScreenCapture com.condor.condor-eye"
echo "  3. launch the app, then grant it ONCE in System Settings →"
echo "     Privacy & Security → Screen Recording. The grant now persists."
