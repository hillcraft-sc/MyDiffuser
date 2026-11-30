#!/bin/sh
# Makes a self-signed certificate for your MQTT broker, so the MyDiffuser app can connect to it over TLS.
#
# Usage: tools/make-broker-cert.sh <address> [more addresses or names ...]
#   tools/make-broker-cert.sh 192.168.1.20 homeassistant.local
# Give every address you will type into the app (an IP address and/or a host name).
#
# Writes broker-cert/mydiffuser-broker.pem (the certificate) and broker-cert/mydiffuser-broker.key (the secret key, keep it private; git ignores the folder),
# and prints the certificate's SHA-256 fingerprint. The app shows the same fingerprint the first time it connects: confirm they match.
set -eu
[ $# -ge 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
out="${CERT_DIR:-broker-cert}"
days="${CERT_DAYS:-3650}"
names=""
for a in "$@"; do
  case "$a" in
    *[!0-9.]*) entry="DNS:$a" ;;      # anything that is not only digits and dots is a name
    *)         entry="IP:$a" ;;
  esac
  names="${names:+$names,}$entry"
done
mkdir -p "$out"
umask 077
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days "$days" \
  -keyout "$out/mydiffuser-broker.key" -out "$out/mydiffuser-broker.pem" \
  -subj "/CN=$1" \
  -addext "subjectAltName=$names" \
  -addext "keyUsage=digitalSignature,keyEncipherment" \
  -addext "extendedKeyUsage=serverAuth" 2>/dev/null
chmod 600 "$out/mydiffuser-broker.key"
echo "Made $out/mydiffuser-broker.pem and $out/mydiffuser-broker.key (valid $days days, for: $names)"
echo
echo "Fingerprint (SHA-256), the app shows this and asks you to confirm it:"
openssl x509 -in "$out/mydiffuser-broker.pem" -noout -fingerprint -sha256 | sed 's/^.*Fingerprint=//'
echo
echo 'Next: copy both files to your broker, then follow Step 5 in SETUP.md. The names are chosen so they do not overwrite a Home Assistant certificate.'
