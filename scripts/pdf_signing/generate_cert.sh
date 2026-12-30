#!/usr/bin/env bash
#
# Generate the self-signed X.509 certificate and RSA private key used by
# Vutuv.PdfSign to sign CV PDF exports. Official OpenSSL CLI, one-shot only:
# the script refuses to overwrite an existing key or certificate (rotation =
# regenerate and restart; old signed exports stay verifiable because the CMS
# carries the old certificate).
#
# Usage:
#   scripts/pdf_signing/generate_cert.sh [output-dir]
#
# Defaults:
#   output-dir   $VUTUV_PDF_SIGNING_DIR or shared/pdf_signing (repo root)
#   key path     $VUTUV_PDF_SIGNING_KEY_PATH or <output-dir>/vutuv-pdf-signing.key
#   cert path    $VUTUV_PDF_SIGNING_CERT_PATH or <output-dir>/vutuv-pdf-signing.pem
#
# Production: run as the app user with the output directory under
# $APP_ROOT/shared/pdf_signing (see docs/ADMINS.md) and point the service at
# VUTUV_PDF_SIGNING_KEY_PATH / VUTUV_PDF_SIGNING_CERT_PATH.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd "$script_dir/../.." && pwd)"
out_dir="${1:-${VUTUV_PDF_SIGNING_DIR:-$repo_root/shared/pdf_signing}}"
key_path="${VUTUV_PDF_SIGNING_KEY_PATH:-$out_dir/vutuv-pdf-signing.key}"
cert_path="${VUTUV_PDF_SIGNING_CERT_PATH:-$out_dir/vutuv-pdf-signing.pem}"
openssl_bin="${OPENSSL_PATH:-openssl}"

if ! command -v "$openssl_bin" >/dev/null 2>&1; then
  echo "generate_cert.sh: openssl not found (install openssl or set OPENSSL_PATH)" >&2
  exit 1
fi

if [ -e "$key_path" ] || [ -e "$cert_path" ]; then
  echo "generate_cert.sh: refusing to overwrite existing key or certificate:" >&2
  echo "  key:  $key_path" >&2
  echo "  cert: $cert_path" >&2
  echo "Remove both explicitly before rotating the signing certificate." >&2
  exit 1
fi

mkdir -p "$(dirname "$key_path")" "$(dirname "$cert_path")"

umask 077

"$openssl_bin" req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
  -keyout "$key_path" -out "$cert_path" \
  -subj "/C=DE/O=vutuv/OU=vutuv PDF signing/CN=vutuv PDF signing" \
  -addext "basicConstraints=critical,CA:FALSE" \
  -addext "keyUsage=critical,digitalSignature,nonRepudiation" \
  -addext "extendedKeyUsage=emailProtection" \
  -addext "subjectKeyIdentifier=hash" \
  -addext "authorityKeyIdentifier=keyid:always"

chmod 600 "$key_path"
chmod 644 "$cert_path"

echo "Generated CV PDF signing key and certificate:"
echo "  key:  $key_path"
echo "  cert: $cert_path"
