#!/usr/bin/env bash
# Generate a local ECDSA keypair for signing RAUC update bundles.
# Keep the private key outside git (default: ~/.rpi-rauc-keys).
set -euo pipefail

KEY_DIR="${1:-$HOME/.rpi-rauc-keys}"
mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR"

if [[ -f "$KEY_DIR/rauc.key.pem" || -f "$KEY_DIR/rauc.cert.pem" ]]; then
    echo "Keys already exist in $KEY_DIR; refusing to overwrite." >&2
    exit 1
fi

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
    -keyout "$KEY_DIR/rauc.key.pem" \
    -out "$KEY_DIR/rauc.cert.pem" \
    -days 3650 -nodes \
    -subj "/CN=rpi-rauc-appliance"

chmod 600 "$KEY_DIR/rauc.key.pem"
chmod 644 "$KEY_DIR/rauc.cert.pem"
echo "Generated RAUC signing keypair in $KEY_DIR"
