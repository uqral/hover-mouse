#!/bin/bash
# Hover Mouse için kişisel kod imzalama sertifikası oluşturur ve giriş Anahtar Zinciri'ne ekler.
# Amaç: her derlemede aynı imza kullanılsın, macOS Erişilebilirlik iznini unutmasın.
# Sertifika yalnız bu Mac'te, yalnız kendi uygulamanı imzalamak içindir. Bir kez çalıştırmak yeterli.
set -euo pipefail

NAME="Hover Mouse Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl   # macOS'un kendi LibreSSL'i: ürettiği .p12 dosyasını Anahtar Zinciri sorunsuz okur

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "Sertifika zaten var: $NAME"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null

# .p12 için tek kullanımlık rastgele parola (dosya hemen silinir).
PASS="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/cert.p12" -passout "pass:$PASS"

# -T: codesign bu anahtarı kullanabilsin.
security import "$TMP/cert.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign >/dev/null

echo "Sertifika oluşturuldu: $NAME"
security find-identity -p codesigning "$KEYCHAIN" | grep "$NAME" || true
