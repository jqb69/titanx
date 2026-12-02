#!/bin/bash
# scripts/generate-agetxt.sh
set -euo pipefail

# === CONFIGURATION ===
USER="ajax"
PROJECT_DIR="/home/$USER/titanx"
SECRETS_TXT="${PROJECT_DIR}/secrets.txt"

log() { echo "[GENERATE-SECRETS $(date '+%H:%M:%S')] $*"; }
error() { echo "[ERROR] $*" >&2; exit 1; }

generate_file() {
    log "Verifying individual secret streams..."

    local required_vars=(
        "OPENROUTER_API_KEY" "OPENROUTER_MODEL"
        "X_API_KEY" "GROK_MODEL"
        "GIT_USER" "GIT_TOKEN"
        "PROJECT_PRIVATE_KEY"
        "TWILIO_SID" "TWILIO_AUTH_TOKEN" "TWILIO_PHONE"
        "GOOGLE_CLIENT_ID"
        "RESEND_API_KEY" "EMAIL_FROM"   
        "DO_API_TOKEN"       
    )

    [[ -z "${OPENROUTER_KEY:-}" ]] && error "OPENROUTER_KEY missing"
    [[ -z "${OPENROUTER_MODEL:-}" ]] && error "OPENROUTER_MODEL missing"
    [[ -z "${X_API_KEY:-}" ]] && error "X_API_KEY missing"
    [[ -z "${GROK_MODEL:-}" ]] && error "GROK_MODEL missing"
    [[ -z "${G_USER:-}" ]] && error "G_USER missing"
    [[ -z "${G_TOKEN:-}" ]] && error "G_TOKEN missing"
    [[ -z "${P_PRIVATE_KEY:-}" ]] && error "P_PRIVATE_KEY missing"
    [[ -z "${TWILIO_SID:-}" ]] && error "TWILIO_SID missing"
    [[ -z "${TWILIO_AUTH_TOKEN:-}" ]] && error "TWILIO_AUTH_TOKEN missing"
    [[ -z "${TWILIO_PHONE:-}" ]] && error "TWILIO_PHONE missing"
    [[ -z "${GOOGLE_CLIENT_ID:-}" ]] && error "GOOGLE_CLIENT_ID missing"
    [[ -z "${RESEND_API_KEY:-}" ]] && error "RESEND_API_KEY missing"
    [[ -z "${EMAIL_FROM:-}" ]] && error "EMAIL_FROM missing"
    [[ -z "${DO_API_TOKEN:-}" ]] && error "DO_API_TOKEN missing"
    
    OLLAMA_BASE_URL=${OLLAMA_BASE_URL:-http://157.245.193.221:11434}
    OLLAMA_MODEL=${OLLAMA_MODEL:-qwen2.5:7b}
    LLM_PRIMARY=${LLM_PRIMARY:-ollama}
    LLM_FALLBACK=${LLM_FALLBACK:-openrouter}
    # 2) Write secrets.txt with proper mapping
    log "Writing mapped variables to secrets.txt..."
    cat <<EOF > "$SECRETS_TXT"
OPENROUTER_API_KEY=${OPENROUTER_KEY}
OPENROUTER_MODEL=${OPENROUTER_MODEL}
X_API_KEY=${X_API_KEY}
GROK_MODEL=${GROK_MODEL}
GIT_USER=${G_USER}
GIT_TOKEN=${G_TOKEN}
PROJECT_PRIVATE_KEY=${P_PRIVATE_KEY}
TWILIO_SID=${TWILIO_SID}
TWILIO_AUTH_TOKEN=${TWILIO_AUTH_TOKEN}
TWILIO_PHONE=${TWILIO_PHONE}
GOOGLE_CLIENT_ID=${GOOGLE_CLIENT_ID}
RESEND_API_KEY=${RESEND_API_KEY}
EMAIL_FROM=${EMAIL_FROM}
DO_API_TOKEN=${DO_API_TOKEN}
OLLAMA_BASE_URL=${OLLAMA_BASE_URL}
OLLAMA_MODEL=${OLLAMA_MODEL}
LLM_PRIMARY=${LLM_PRIMARY}
LLM_FALLBACK=${LLM_FALLBACK}
EOF

    # 3) Integrity check
    for v in "${required_vars[@]}"; do
        grep -q "^${v}=" "$SECRETS_TXT" || error "Failed to write $v to secrets.txt!"
    done

    # 4) Permissions
    chmod 600 "$SECRETS_TXT"
    chown "$USER":"$USER" "$SECRETS_TXT"

    log "✅ secrets.txt generated and verified successfully"
}


# Execute
generate_file
