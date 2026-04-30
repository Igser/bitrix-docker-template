#!/usr/bin/env bash
# =============================================================================
# Generium Bitrix Docker — installer
# Idempotent: safe to re-run. Performs first-time setup (or top-up):
#   1. Creates .env from .env.example if missing
#   2. Generates a random PUSH_SECURITY_KEY
#   3. Ensures host-side directories exist (~/.ssh for workspace mount)
#   4. Downloads bitrixsetup.php into ./www if absent
#   5. Builds & starts the docker compose stack
# =============================================================================

set -euo pipefail

cd "$(dirname "$0")"

GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
RED='\033[0;31m'
NC='\033[0m'

step() { echo -e "${BLUE}==>${NC} $*"; }
ok()   { echo -e "${GREEN}OK${NC}  $*"; }
warn() { echo -e "${YELLOW}!!${NC}  $*"; }
err()  { echo -e "${RED}ERR${NC} $*"; }

# -----------------------------------------------------------------------------
# Pre-flight checks
# -----------------------------------------------------------------------------
step "Checking dependencies"
command -v docker >/dev/null 2>&1 || { err "docker is not installed or not in PATH"; exit 1; }
docker compose version >/dev/null 2>&1 || { err "'docker compose' v2 is required"; exit 1; }
ok "docker + docker compose available"

# -----------------------------------------------------------------------------
# 1. .env bootstrap
# -----------------------------------------------------------------------------
step "Preparing .env"
if [[ ! -f .env ]]; then
    cp .env.example .env
    ok ".env created from .env.example"
else
    ok ".env already exists — keeping current values"
fi

# -----------------------------------------------------------------------------
# 2. Push security key
# -----------------------------------------------------------------------------
step "Ensuring PUSH_SECURITY_KEY is set"
current_key=$(grep -E '^PUSH_SECURITY_KEY=' .env | cut -d= -f2- || true)
if [[ -z "${current_key}" || "${current_key}" == "changeme_random_secret_key" ]]; then
    new_key=$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 32)
    # Cross-platform sed in-place (BSD/GNU)
    if sed --version >/dev/null 2>&1; then
        sed -i "s|^PUSH_SECURITY_KEY=.*|PUSH_SECURITY_KEY=${new_key}|" .env
    else
        sed -i '' "s|^PUSH_SECURITY_KEY=.*|PUSH_SECURITY_KEY=${new_key}|" .env
    fi
    ok "PUSH_SECURITY_KEY generated"
else
    ok "PUSH_SECURITY_KEY already configured"
fi

# -----------------------------------------------------------------------------
# 3. Host-side directories
# -----------------------------------------------------------------------------
step "Preparing host directories"
mkdir -p www logs/php logs/nginx logs/apache logs/db percona/init mysql/init
mkdir -p "${HOME}/.ssh" 2>/dev/null || true
ok "directories ready"

# -----------------------------------------------------------------------------
# 4. Bitrix installer download
# -----------------------------------------------------------------------------
step "Downloading bitrixsetup.php"
if [[ -f www/bitrixsetup.php ]]; then
    ok "www/bitrixsetup.php already present"
elif [[ -f www/index.php ]]; then
    ok "www/ already contains a Bitrix installation — skipping"
else
    if curl -fsSL --connect-timeout 10 \
        -o www/bitrixsetup.php \
        https://www.1c-bitrix.ru/download/scripts/bitrixsetup.php; then
        ok "www/bitrixsetup.php downloaded"
    else
        warn "Could not download bitrixsetup.php — download it manually later"
        rm -f www/bitrixsetup.php
    fi
fi

# -----------------------------------------------------------------------------
# 5. Build & start
# -----------------------------------------------------------------------------
step "Building images (first run can take a while)"
docker compose build

step "Starting stack"
docker compose up -d

step "Service status"
docker compose ps

cat <<'EOF'

==============================================================================
  Generium Bitrix is up.

  Open one of:
    - http://localhost/                (default)
    - http://bitrix.local/             (after adding to your hosts file)

  Adminer (DB UI):  http://localhost:8080
    Server:   db
    User:     ${MYSQL_USER from .env}
    Password: ${MYSQL_PASSWORD from .env}
    Database: ${MYSQL_DATABASE from .env}

  Useful commands:
    make ps           # show services
    make logs         # tail logs
    make shell        # workspace dev shell
    make down         # stop everything
    make help         # full command list
==============================================================================
EOF
