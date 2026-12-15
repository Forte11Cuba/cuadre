#!/usr/bin/env bash
set -euo pipefail

BASE="https://raw.githubusercontent.com/Forte11Cuba/cuadre/main/deploy"
DIR="/root/cuadre"
CADDYFILE="/root/tasak/Caddyfile.local"

mkdir -p "$DIR/secrets"
cd "$DIR"

if [ ! -f "$DIR/.env" ] || grep -q "unexpected\|docker-compose" "$DIR/.env" 2>/dev/null; then
  JWT_GEN=$(openssl rand -hex 32)
  cat > "$DIR/.env" <<EOF
POSTGRES_USER=cuadre
POSTGRES_PASSWORD=CuadrePg2026Secure!
POSTGRES_DB=cuadre
DATABASE_URL=postgres://cuadre:CuadrePg2026Secure!@cuadre-postgres:5432/cuadre
PORT=8080
RUST_LOG=info
JWT_SECRET=${JWT_GEN}
UPLOADS_DIR=/data/uploads
CORS_ALLOWED_ORIGINS=https://cuadre.bitride.rent
INIT_ADMIN_USER=admin
INIT_ADMIN_PASS=CuadreAdmin2026!
INIT_PARTNER_USER=socio
INIT_PARTNER_PASS=CuadreSocio2026!
EOF
  echo ">>> .env creado en $DIR/.env"
fi

curl -fsSL "$BASE/docker-compose.vps.yml" -o "$DIR/docker-compose.yml"
echo ">>> docker-compose.yml descargado"

docker compose up -d

if ! grep -q "cuadre.bitride.rent" "$CADDYFILE"; then
  curl -fsSL "$BASE/Caddyfile.snippet" >> "$CADDYFILE"
  echo ">>> Bloque cuadre.bitride.rent añadido a $CADDYFILE"
fi

docker exec tasak-caddy-1 caddy reload --config /etc/caddy/Caddyfile
echo ">>> Caddy recargado. Probando salud..."
sleep 3
curl -fsS https://cuadre.bitride.rent/health && echo ""
echo ">>> LISTO! Abre https://cuadre.bitride.rent"
