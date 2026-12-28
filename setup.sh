#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

chmod +x \
    "${REPO_DIR}/setup.sh" \
    "${REPO_DIR}/install.sh" \
    "${REPO_DIR}/env.sh" \
    "${REPO_DIR}/bin/"* 2>/dev/null || true

exec "${REPO_DIR}/bin/meteo" "$@"
