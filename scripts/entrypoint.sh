#!/bin/bash
# scripts/entrypoint.sh
set -euo pipefail

# Activate the isolated Python virtual environment embedded inside the base image
if [[ -f "/opt/hermes/.venv/bin/activate" ]]; then
    echo "[ENTRYPOINT] Activating image virtual environment..."
    source "/opt/hermes/.venv/bin/activate"
fi
# Choose config based on env
if [[ "${HERMES_PROVIDER:-}" == "xai" ]]; then
    echo "[ENTRYPOINT] Using xai config"
    cp -f /opt/data/config-xai.yaml /opt/data/config.yaml
else
    echo "[ENTRYPOINT] Using openrouter config"
    cp -f /opt/data/config-openrouter.yaml /opt/data/config.yaml
fi


echo "[ENTRYPOINT] Launching Hermes Gateway on 0.0.0.0:8642..."

# CRITICAL: Force Hermes to listen on all interfaces
exec hermes gateway run 
