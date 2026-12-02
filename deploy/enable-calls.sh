#!/usr/bin/env bash
# Görüntülü/sesli aramayı (LiveKit) sunucuda açar. Sunucuda çalışır:
#   ssh deploy@photomunity.com 'bash -s' < deploy/enable-calls.sh
# Anahtarları sunucuda üretir ve .env'ye ekler; anahtarları ekrana YAZDIRMAZ. Zaten varsa dokunmaz.
set -euo pipefail
cd /opt/photomunity/deploy

if ! grep -q '^LIVEKIT_API_KEY=.' .env; then
  key="API$(openssl rand -hex 8)"
  secret="$(openssl rand -hex 32)"
  {
    echo ""
    echo "# Görüntülü/sesli arama (LiveKit)"
    echo "LIVEKIT_API_KEY=${key}"
    echo "LIVEKIT_API_SECRET=${secret}"
  } >> .env
  echo "LiveKit anahtarları eklendi."
else
  echo "LiveKit anahtarları zaten var, değiştirilmedi."
fi

# COMPOSE_PROFILES=calls (varsa ve boşsa doldurur, yoksa ekler)
if grep -q '^COMPOSE_PROFILES=' .env; then
  if ! grep -q '^COMPOSE_PROFILES=.*calls' .env; then
    sed -i 's/^COMPOSE_PROFILES=\(.*\)$/COMPOSE_PROFILES=\1,calls/; s/^COMPOSE_PROFILES=,calls$/COMPOSE_PROFILES=calls/' .env
  fi
else
  echo "COMPOSE_PROFILES=calls" >> .env
fi
echo "Profil: $(grep '^COMPOSE_PROFILES=' .env)"

docker compose up -d --force-recreate api worker caddy livekit
echo "---"
docker compose ps livekit api --format '{{.Service}}: {{.Status}}'
