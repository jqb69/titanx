#!/bin/bash
# scripts/install-titanx-docker.sh
set -euo pipefail

USER="ajax"
PROJECT_DIR="/home/${USER}/titanx"
HERMES_DATA="${PROJECT_DIR}/.hermes"
DOCKER_DIR="${PROJECT_DIR}/docker"
SECRETS_AGE="${HERMES_DATA}/secrets.age"

log() { echo "[$(date '+%H:%M:%S')] [DOCKER-INSTALL] $*"; }
error() { echo "[ERROR] $*" >&2; exit 1; }

# ====================== ROOT FUNCTIONS ======================

check_root() {
    [[ $EUID -eq 0 ]] || error "This script must be run as root"
}

wait_for_apt_lock() {
    log "[PRE-FLIGHT] Waiting for apt/dpkg locks..."
    local timeout=120 waited=0
    while [[ $waited -lt $timeout ]]; do
        if ! fuser /var/lib/dpkg/lock-frontend >/dev/null 2>&1 && \
           ! fuser /var/lib/apt/lists/lock >/dev/null 2>&1 && \
           ! pgrep -x apt-get >/dev/null 2>&1 && \
           ! pgrep -x dpkg >/dev/null 2>&1; then
            log "[PRE-FLIGHT] ✓ Apt is clear"
            return 0
        fi
        log "[PRE-FLIGHT] ⚠️ Lock held, waiting 8s..."
        sleep 8
        waited=$((waited + 8))
    done
    error "Timeout waiting for apt locks"
}

check_prerequisites() {
    log "Checking prerequisites..."
    [[ -f "$SECRETS_AGE" ]] || error "secrets.age not found!"
    log "✓ secrets.age found"
}

check_and_install_age() {
    log "Checking for age..."
    if command -v age >/dev/null 2>&1; then
        log "✓ age already installed"
        return 0
    fi
    log "Installing age..."
    apt-get update -qq && apt-get install -y age
    log "✓ age installed"
}

install_docker() {
    log "Installing Docker..."
    apt-get update -qq
    apt-get install -y -qq curl ufw fail2ban
    if ! command -v docker >/dev/null 2>&1; then
        curl -fsSL https://get.docker.com | sh
    fi
    apt-get install -y -qq docker-compose-plugin
    usermod -aG docker "$USER"
    log "✓ Docker installed successfully"
}

setup_ufw() {
    log "Configuring UFW firewall..."
    ufw allow 22/tcp comment 'SSH Access' || true
    ufw allow 8642/tcp comment 'Hermes Gateway' || true
    ufw allow 8643/tcp comment 'Hermes Avangarde' || true
    ufw default deny incoming
    ufw default allow outgoing

    if ufw status | grep -q "Status: active"; then
        ufw reload
        log "✓ UFW reloaded with rules"
    else
        ufw --force enable
        log "✓ UFW enabled with secure defaults"
    fi
}

# ====================== AJAX FUNCTIONS ======================

cleanup_stale_docker() {
    log "Cleaning stale containers..."
    docker rm -f $(docker ps -a --format '{{.Names}}' | grep -E 'hermes|redis|web|caddy|titanx-web' || true) 2>/dev/null || true
    docker network rm titanx-net 2>/dev/null || true
    log "✓ Stale resources cleaned"
}
# ====================== HELPER FUNCTIONS (place BEFORE configure_and_launch_hermes) ======================

upsert_env_entry() {
    local key="$1"
    local val="$2"
    local env_file="$3"
    local tmp_file
    tmp_file=$(mktemp)

    # If the environment file doesn't exist, create it empty
    touch "$env_file"

    # Stream lines out cleanly, filtering out the targeted key
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" != "${key}"=* ]]; then
            echo "$line" >> "$tmp_file"
        fi
    done < "$env_file"

    # Append the clean new key=value mapping directly
    echo "${key}=${val}" >> "$tmp_file"

    # Atomically move the clean state into place
    mv "$tmp_file" "$env_file"
    chmod 600 "$env_file"
}

write_docker_compose() {
    local redis_pass="${1:?redis_pass missing}"
    local api_key="${2:?api_key missing}"
    local openrouter_model="${3:-openrouter/free}"
    local grok_model="${4:-grok-4.7}"

    local RUNNER_UID=1000
    local RUNNER_GID=1000

    log "🛠️ Writing docker-compose.yml with proper variable substitution..."

    # Make sure key variables are available for expansion
    #local HERMES_DATA="${HERMES_DATA:-/home/ajax/titanx/.hermes}"
    local WORKSPACE_MAIN="${WORKSPACE_MAIN:-/home/ajax/titanx/workspace}"

    cat > "${DOCKER_DIR}/docker-compose.yml" << EOF


networks:
  titanx-net:
    name: titanx-net
    driver: bridge

services:
  redis:
    image: redis:7-alpine
    container_name: redis
    restart: unless-stopped
    command: redis-server --requirepass "${redis_pass}" --appendonly yes
    ports:
      - "127.0.0.1:6379:6379"
    volumes:
      - redis_data:/data
    networks:
      - titanx-net

  hermes:
    image: nousresearch/hermes-agent:latest
    container_name: titanx-hermes
    restart: unless-stopped
    user: "${RUNNER_UID}:${RUNNER_GID}"
    working_dir: /workspace
    env_file:
      - hermes.env
    ports:
      - "127.0.0.1:8642:8642"
    depends_on:
      - redis
    volumes:
      - ${HERMES_DATA}:/opt/data
      - ${WORKSPACE_MAIN}:/workspace
      - ${WORKSPACE_MAIN}/uploaded:/workspace/uploaded
      - /home/${USER}/.ssh:/opt/ssh:ro
    environment:
      - REDIS_URL=redis://:${redis_pass}@redis:6379/0
      - MEMORY_BACKEND=redis
      - TERMINAL_BACKEND=docker
      - API_SERVER_KEY=${api_key}
      - OPENROUTER_MODEL=${openrouter_model}
      - WORKSPACE_DIR=/workspace
      - UPLOAD_DIR=/workspace/uploaded
      - HOST=0.0.0.0
      - PORT=8642
    entrypoint: ["/bin/bash", "/opt/data/entrypoint.sh"]
    networks:
      - titanx-net

  hermes-avangarde:
    image: nousresearch/hermes-agent:latest
    container_name: hermes-avangarde
    restart: unless-stopped
    user: "${RUNNER_UID}:${RUNNER_GID}"
    working_dir: /workspace
    ports:
      - "127.0.0.1:8643:8642"
    env_file:
      - hermes.env
    depends_on:
      - redis
      - hermes
    volumes:
      - ${HERMES_DATA}:/opt/data
      - ${WORKSPACE_MAIN}/avangarde:/workspace
      - ${WORKSPACE_MAIN}/uploaded:/workspace/uploaded
      - /home/${USER}/.ssh:/opt/ssh:ro
    environment:
      - REDIS_URL=redis://:${redis_pass}@redis:6379/0
      - MEMORY_BACKEND=redis
      - TERMINAL_BACKEND=docker
      - API_SERVER_KEY=${api_key}
      - OPENROUTER_MODEL=${grok_model} 
      - HERMES_MODEL=${grok_model}
      - HERMES_PROVIDER=xai
      - WORKSPACE_DIR=/workspace
      - UPLOAD_DIR=/workspace/uploaded
      - HOST=0.0.0.0
      - PORT=8642
    entrypoint: ["/bin/bash", "/opt/data/entrypoint.sh"]
    networks:
      - titanx-net

volumes:
  redis_data:
EOF

    chmod 644 "${DOCKER_DIR}/docker-compose.yml"
    chown "${RUNNER_UID}:${RUNNER_GID}" "${DOCKER_DIR}/docker-compose.yml"

    log "✓ docker-compose.yml written successfully"
}

setup_workspace() {
    log "Setting up shared workspace with uploaded vault..."

    local workspace_main="${PROJECT_DIR}/workspace"
    local UPLOAD_DIR="${workspace_main}/uploaded"
    local AVANGARDE_DIR="${workspace_main}/avangarde"

    mkdir -p "$workspace_main" "$UPLOAD_DIR" "$AVANGARDE_DIR"

    local RUNNER_UID="${RUNNER_UID:-$(id -u $USER 2>/dev/null || echo 1000)}"
    local RUNNER_GID="${RUNNER_GID:-$(id -g $USER 2>/dev/null || echo 1000)}"

    log "🔒 Ownership → UID:${RUNNER_UID} GID:${RUNNER_GID}"
    chown -R "${RUNNER_UID}:${RUNNER_GID}" "$workspace_main"

    chmod 775 "$workspace_main" "$AVANGARDE_DIR"
    chmod 777 "$UPLOAD_DIR"

    log "✅ Workspace ready → ${UPLOAD_DIR}"
}

setup_llmvariables() {
    local env_file="$1"
    local ollama_base_url="${2:-}"
    local ollama_model="${3:-qwen2.5:7b}"
    local llm_primary="${4:-ollama}"
    local llm_fallback="${5:-openrouter/free}"

    # defaults if secrets had nothing
    ollama_base_url="${ollama_base_url:-http://157.245.193.221:11434}"
    ollama_model="${ollama_model:-qwen2.5:7b}"

    upsert_env_entry "OLLAMA_BASE_URL" "$ollama_base_url" "$env_file"
    upsert_env_entry "OLLAMA_MODEL" "$ollama_model" "$env_file"
    upsert_env_entry "LLM_PRIMARY" "$llm_primary" "$env_file"
    upsert_env_entry "LLM_FALLBACK" "$llm_fallback" "$env_file"
    log "✓ LLM vars → primary=${llm_primary} ollama=${ollama_base_url}"
}

setup_hermes_model_config() {
    local data_dir="$1"
    local openrouter_model="${2:-openrouter/free}"
    local grok_model="${3:-grok-4.7}"
    local uid="${4:-1000}"
    local gid="${5:-1000}"

    mkdir -p "$data_dir"

    # Named configs (never overwrite each other)
    cat > "${data_dir}/config-openrouter.yaml" << EOF
model:
  default: "${openrouter_model}"
  provider: openrouter
EOF

    cat > "${data_dir}/config-xai.yaml" << EOF
model:
  default: "${grok_model}"
  provider: xai
EOF

    # Default config.yaml = OpenRouter (main Hermes)
    cp "${data_dir}/config-openrouter.yaml" "${data_dir}/config.yaml"

    chown "${uid}:${gid}" \
        "${data_dir}/config.yaml" \
        "${data_dir}/config-openrouter.yaml" \
        "${data_dir}/config-xai.yaml" 2>/dev/null || true
    chmod 644 "${data_dir}/config.yaml" \
              "${data_dir}/config-openrouter.yaml" \
              "${data_dir}/config-xai.yaml"

    log "✓ Wrote config-openrouter.yaml + config-xai.yaml in ${data_dir}"
}

setup_do_token_file() {
    local token="$1"
    local data_dir="${2:-$HERMES_DATA}"
    local uid="${3:-1000}"
    local gid="${4:-1000}"

    [[ -n "$token" ]] || return 0

    mkdir -p "$data_dir"
    printf '%s' "$token" > "${data_dir}/do_api_token"
    chmod 600 "${data_dir}/do_api_token"
    chown "${uid}:${gid}" "${data_dir}/do_api_token" 2>/dev/null || true
    log "✓ DO token file written → ${data_dir}/do_api_token"
}


# ====================== MAIN CONFIGURATION ======================
configure_and_launch() {
    # ----------------------------------------------------------------------
    # 0️⃣ Global Safety
    # ----------------------------------------------------------------------
    #set -euo pipefail
    log "🔐 Starting hardened TitanX Docker deployment…"

    # ----------------------------------------------------------------------
    # 1️⃣ Runtime Context
    # ----------------------------------------------------------------------
    local RUNNER_UID="${RUNNER_UID:-$(id -u $USER)}"
    local RUNNER_GID="${RUNNER_GID:-$(id -g $USER)}"
    local workspace_main="${PROJECT_DIR}/workspace"
    local workspace_avangarde="${workspace_main}/avangarde"
    local env_file="${DOCKER_DIR}/hermes.env"
    local git_log="${PROJECT_DIR}/git_operation.log"
    local age_key="${AGE_ID:-/home/$USER/.ssh/id_ed25519}"
    local resend_api_key="" 
    local do_api_token=""
    local ollama_base_url="" 
    local ollama_model=""
    local llm_primary="" 
    local llm_fallback=""
    local openrouter_model=""
    local email_from=""
    local grok_model=""
    local xai_key=""

    # ----------------------------------------------------------------------
    # 2️⃣ Dependency Assertions
    # ----------------------------------------------------------------------
    command -v age >/dev/null || error "Missing required binary: age"
    command -v openssl >/dev/null || error "Missing required binary: openssl"
    command -v docker >/dev/null || error "Missing required binary: docker"
    docker compose version >/dev/null || error "Missing required plugin: docker compose"
    [[ -f "$age_key" ]] || error "Age identity key not found at $age_key"
    [[ -f "$SECRETS_AGE" ]] || error "Encrypted secrets envelope not found at $SECRETS_AGE"

    # ----------------------------------------------------------------------
    # 3️⃣ Directory & Permissions
    # ----------------------------------------------------------------------
    log "📁 Creating required directories…"
    mkdir -p "$DOCKER_DIR" "$HERMES_DATA" "$workspace_main" "$workspace_avangarde"
    setup_workspace   # Now safe

    log "🔒 Applying strict ownership..."
    chown -R "${RUNNER_UID}:${RUNNER_GID}" "$HERMES_DATA" "$workspace_main"
    chmod 700 "$HERMES_DATA"
    #chmod 2770 "$workspace_main" "$workspace_avangarde"

    if ! find "$workspace_main" -type d -exec chmod 2770 {} + 2>/dev/null; then
        log "⚠️ Recursive chmod on $workspace_main failed – proceeding"
    fi
    
    # ----------------------------------------------------------------------
    # 4️⃣ Git Sync (Atomic)
    # ----------------------------------------------------------------------
    if [[ -d "${PROJECT_DIR}/.git" ]]; then
        log "🔄 Synchronizing repository state…"
        pushd "$PROJECT_DIR" >/dev/null
        local default_branch
        default_branch=$(git remote show origin 2>/dev/null | grep 'HEAD branch' | awk '{print $NF}') || default_branch="main"
        git fetch origin "$default_branch" >>"$git_log" 2>&1 || log "⚠️ git fetch failed – using local state"
        git reset --hard "origin/${default_branch}" >>"$git_log" 2>&1 || log "⚠️ git reset failed – assuming dirty working tree"
        popd >/dev/null
    fi

    # ----------------------------------------------------------------------
    # 5️⃣ Pull Existing API Key
    # ----------------------------------------------------------------------
    local current_api_key=""
    if [[ -f "$env_file" ]]; then
        current_api_key=$(grep '^API_KEY=' "$env_file" | head -n1 | cut -d= -f2- | tr -d '"') || current_api_key=""
    fi

    # ----------------------------------------------------------------------
    # 6️⃣ Decrypt Secrets (Safe In-Memory)
    # ----------------------------------------------------------------------
    local temp_env
    temp_env=$(mktemp -p "$DOCKER_DIR" env.XXXXXX) || error "Failed to create temporary file"
    trap 'rm -f "$temp_env"' EXIT

    log "🔓 Decrypting secrets…"
    if ! age -d -i "$age_key" "$SECRETS_AGE" >"$temp_env" 2>/dev/null; then
        error "Decryption of $SECRETS_AGE failed"
    fi

    
    local redis_pass="" openrouter_model=""
    local openrouter_api_key="" git_user="" github_token=""
    local secret_key="" twilio_auth_token="" twilio_phone="" google_client_id=""

    while IFS='=' read -r key val || [[ -n $key ]]; do
        key=$(printf '%s' "$key" | tr -d '[:space:]')
        [[ -z "$key" || "$key" == \#* ]] && continue
        val=$(printf '%s' "$val" | sed -e 's/^"//' -e 's/"$//')
        case "$key" in
            REDIS_PASSWORD) redis_pass="$val" ;;
            OPENROUTER_MODEL) openrouter_model="$val" ;;
            OPENROUTER_API_KEY) openrouter_api_key="$val" ;;
            GROK_MODEL) grok_model="$val" ;;
            X_API_KEY) xai_key="$val" ;;
            GIT_USER) git_user="$val" ;;
            GIT_TOKEN) github_token="$val" ;;
            SECRET_KEY) secret_key="$val" ;;
            TWILIO_AUTH_TOKEN) twilio_auth_token="$val" ;;
            TWILIO_PHONE) twilio_phone="$val" ;;
            GOOGLE_CLIENT_ID) google_client_id="$val" ;;
            RESEND_API_KEY) resend_api_key="$val" ;;       # ← ADD
            EMAIL_FROM) email_from="$val" ;;               # ← ADD
            DO_API_TOKEN) do_api_token="$val" ;;
            OLLAMA_BASE_URL) ollama_base_url="$val" ;;
            OLLAMA_MODEL) ollama_model="$val" ;;
            LLM_PRIMARY) llm_primary="$val" ;;
            LLM_FALLBACK) llm_fallback="$val" ;;
        esac
    done <"$temp_env"

    [[ -n "$redis_pass" ]] || error "Decrypted REDIS_PASSWORD is empty"

    if [[ -z "$openrouter_model" ]]; then
        openrouter_model="openrouter/free"
        log "⚠️ OPENROUTER_MODEL missing – using default openrouter free tier target"
    fi
    if [[ -z "$grok_model" ]]; then
        grok_model="grok-4.7"
        log "⚠️ GROK_MODEL missing – using default grok-4.7"
    fi
    rm -f "$temp_env"
    trap - EXIT

    # ----------------------------------------------------------------------
    # 7️⃣ API_KEY — Strict Evaluation
    # ----------------------------------------------------------------------
    local API_KEY="${API_SERVER_KEY:-$current_api_key}"
    if [[ -z "$API_KEY" ]]; then
        log "Neither memory execution contexts nor configuration files contain active tokens. Generating fresh context..."
        API_KEY=$(openssl rand -hex 32)
        export API_SERVER_KEY="$API_KEY"
        log "✓ Generated new dynamic API_KEY asset context"
    else
        log "✓ Reusing active API_KEY context securely via prioritized priority chain"
        if [[ "$API_KEY" == "$current_api_key" ]]; then
            export API_SERVER_KEY="$API_KEY"
            log "✓ Reusing active API_KEY in env file"
        fi
    fi
    
    # --- SECRET_KEY (generate if missing) ---
    if [[ -z "$secret_key" ]]; then
        log "⚠️ SECRET_KEY missing – generating a fresh 32-byte key"
        secret_key=$(openssl rand -hex 32)
    fi

    if [[ -n "$twilio_phone" ]]; then
        # normalize whitespace
        twilio_phone=$(printf '%s' "$twilio_phone" | tr -d '[:space:]')
        if ! [[ "$twilio_phone" =~ ^\+[0-9]{7,15}$ ]]; then
            log "⚠️ TWILIO_PHONE has invalid format ('$twilio_phone'); will not write to hermes.env"
            twilio_phone=""
        fi
    fi

    # ----------------------------------------------------------------------
    # 8️⃣ hermes.env Upsert
    # ----------------------------------------------------------------------
    [[ -f "$env_file" ]] || touch "$env_file"
    chmod 600 "$env_file"

    log "📝 Updating entries within hermes.env..."
    if [[ -n "$openrouter_api_key" ]]; then
        upsert_env_entry "OPENROUTER_API_KEY" "$openrouter_api_key" "$env_file"
    fi
    if [[ -n "$xai_key" ]]; then
        upsert_env_entry "X_API_KEY" "$xai_key" "$env_file"
        upsert_env_entry "XAI_API_KEY" "$xai_key" "$env_file"   # Hermes native name
    fi
    if [[ -n "$git_user" ]]; then
        upsert_env_entry "GIT_USER" "$git_user" "$env_file"
    fi
    if [[ -n "$github_token" ]]; then
        upsert_env_entry "GIT_TOKEN" "$github_token" "$env_file"
        log "✓ GIT_TOKEN in $env_file updated!"
    fi
    upsert_env_entry "REDIS_PASSWORD" "$redis_pass" "$env_file"
    upsert_env_entry "OPENROUTER_MODEL" "$openrouter_model" "$env_file"
    upsert_env_entry "GROK_MODEL" "$grok_model" "$env_file"
    upsert_env_entry "API_KEY" "$API_KEY" "$env_file"
    if [[ -n "$secret_key" ]]; then
        upsert_env_entry "SECRET_KEY" "$secret_key" "$env_file"
    fi
    if [[ -n "$twilio_auth_token" ]]; then
        upsert_env_entry "TWILIO_AUTH_TOKEN" "$twilio_auth_token" "$env_file"
    fi
    if [[ -n "$twilio_phone" ]]; then
        upsert_env_entry "TWILIO_PHONE" "$twilio_phone" "$env_file"
    fi
    if [[ -n "$google_client_id" ]]; then
        upsert_env_entry "GOOGLE_CLIENT_ID" "$google_client_id" "$env_file"
    fi
    
    # Email (Resend)
    if [[ -n "$resend_api_key" ]]; then
        upsert_env_entry "RESEND_API_KEY" "$resend_api_key" "$env_file"
    fi
    if [[ -n "$email_from" ]]; then
        upsert_env_entry "EMAIL_FROM" "$email_from" "$env_file"
    fi
    #do _api
    if [[ -n "$do_api_token" ]]; then
        upsert_env_entry "DO_API_TOKEN" "$do_api_token" "$env_file"
    fi
    setup_do_token_file "$do_api_token" "$HERMES_DATA" "$RUNNER_UID" "$RUNNER_GID"
    # ALWAYS resolve before writing config.yaml
    ollama_base_url="${ollama_base_url:-http://157.245.193.221:11434}"
    ollama_model="${ollama_model:-qwen2.5:7b}"
    openrouter_model="${openrouter_model:-openrouter/free}"

    setup_llmvariables "$env_file" "$ollama_base_url" "$ollama_model" \
    "${llm_primary:-ollama}" "${llm_fallback:-openrouter}"

    # Main Hermes stays on OpenRouter
    setup_hermes_model_config \
        "$HERMES_DATA" \
        "${openrouter_model:-openrouter/free}" \
        "${grok_model:-grok-4.7}" \
        "$RUNNER_UID" \
        "$RUNNER_GID"

    # ----------------------------------------------------------------------
    # 9️⃣ Render Compose + Entrypoint + Launch (3 parameters now)
    # ----------------------------------------------------------------------
    write_docker_compose "$redis_pass" "$API_KEY" "$openrouter_model" "$grok_model" 

    if [ ! -f "${HERMES_DATA}/entrypoint.sh" ]; then
    cat > "${HERMES_DATA}/entrypoint.sh" << 'EOF'
#!/bin/bash
set -e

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
exec /usr/local/bin/hermes gateway run --host 0.0.0.0 --port 8642
EOF
    fi
    
    chmod +x "${HERMES_DATA}/entrypoint.sh"
    chown "${RUNNER_UID}:${RUNNER_GID}" "${HERMES_DATA}/entrypoint.sh"

    log "🧹 Removing stale infrastructure containers..."
   
    cd "$DOCKER_DIR" || error "Cannot cd to $DOCKER_DIR"

    # Safe cleanup - only targets containers defined in current compose file
    docker compose -f docker-compose.yml down --remove-orphans --volumes 2>/dev/null || true

    # Optional: Extra safety (remove any old hermes containers by name)
    cleanup_stale_docker

    log "✓ Stale containers cleaned"

    log "🚀 Launching TitanX stack via isolated manifest rules"
    pushd "$DOCKER_DIR" >/dev/null
    local attempts=0 max_attempts=5

    until docker compose -f docker-compose.yml up -d --force-recreate redis hermes hermes-avangarde; do
        ((attempts++))
        if (( attempts >= max_attempts )); then
            error "Fatal: Infrastructure orchestration failed to deploy background services after $attempts loops."
        fi
        log "⏳ Rescheduling execution deployment sequence in 3s ($attempts/$max_attempts)..."
        sleep 3
    done
    popd >/dev/null

    log "✅ Deployment complete – all prioritized services are up"
}



# ====================== MAIN ROUTER ======================

MODE=${1:-}

if [[ "$MODE" == "--root" ]]; then
    log "=== Executing Root Infrastructure Phase ==="
    check_root
    wait_for_apt_lock
    check_prerequisites
    check_and_install_age
    install_docker
    setup_ufw
    log "✅ Root Phase Complete."

elif [[ "$MODE" == "--ajax" ]]; then
    log "=== Executing Ajax Application Phase ==="
    if [[ $EUID -eq 0 ]]; then
        error "The --ajax phase must NOT be run as root."
    fi
    configure_and_launch
    log "✅ Ajax Phase Complete."
    
else
    error "Usage: $0 [--root | --ajax]"
fi
