#!/bin/bash
# scripts/entrypoint.sh
set -euo pipefail

# Activate the isolated Python virtual environment embedded inside the base image
if [[ -f "/opt/hermes/.venv/bin/activate" ]]; then
    echo "[ENTRYPOINT] Activating image virtual environment..."
    source "/opt/hermes/.venv/bin/activate"
fi
# Avangarde override: if HERMES_PROVIDER=xai is set, rewrite config.yaml
if [[ "${HERMES_PROVIDER:-}" == "xai" ]]; then
    echo "[ENTRYPOINT] Avangarde detected → writing xai config"
    cat > /opt/data/config.yaml << YAML
model:
  default: "${HERMES_MODEL:-grok-4.7}"
  provider: xai
YAML
fi

echo "[ENTRYPOINT] Launching Hermes Gateway on 0.0.0.0:8642..."

# CRITICAL: Force Hermes to listen on all interfaces
exec hermes gateway run 
