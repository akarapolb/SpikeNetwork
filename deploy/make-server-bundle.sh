#!/usr/bin/env bash
# Package everything needed to deploy spike-relay + apns-gateway + Caddy + coturn on a Linux VPS via Docker Compose.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/dist"
OUT_FILE="$OUT_DIR/spike-server-deploy.tar.gz"

mkdir -p "$OUT_DIR"
rm -f "$OUT_FILE"

tar -czf "$OUT_FILE" \
  -C "$ROOT" \
  --exclude='target' \
  --exclude='.git' \
  --exclude='node_modules' \
  --exclude='*.DS_Store' \
  .dockerignore \
  Cargo.toml \
  Cargo.lock \
  core \
  relay \
  mls \
  cli \
  app \
  mobile \
  ios/rust \
  deploy

ls -lh "$OUT_FILE"
echo "==> Upload with: scp dist/spike-server-deploy.tar.gz user@your-server:"
echo "==> On server:   mkdir -p spike && tar xzf spike-server-deploy.tar.gz -C spike && cd spike/deploy && cp .env.example .env && nano .env && docker compose up -d --build"
