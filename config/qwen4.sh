#!/usr/bin/env bash
# Qwen4-35B-A3B • RTX 5090 • Basalt P24 + separate vectors + DFlash2
# For kit installs use start-stack.sh {start|status|logs|restart|stop}.
# See README.md and VERSIONS.md for tuning, empty overrides and access control.
# Keep the model and cache paths inside the install directory by default.
set -euo pipefail

IMAGE="${IMAGE:-basalt-qwen4:p24-0.8.0}"
CONTAINER="${CONTAINER:-basalt-qwen4-p24}"
MODEL_DIR="${MODEL_DIR:-$HOME/basalt-stack-p24/models}"
PACK="${PACK:-$MODEL_DIR/Qwen4-35B-A3B-NVFP4.basalt}"
CACHE_DIR="${CACHE_DIR:-$HOME/basalt-stack-p24/cache}"
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-18185}"
MAX_CONTEXT="${MAX_CONTEXT:-1048576}"
MAX_RUNNING="${MAX_RUNNING:-64}"
KV="${KV:-nvfp4}"
KV_POOL="${KV_POOL:-on}"
VRAM_RESERVE_MIB="${VRAM_RESERVE_MIB:-700}"
EXP="${EXP:-}"
DRAFTER="${DRAFTER:-dflash2}"
# These optional flags accept empty overrides. EXTRA_ARGS replaces the full vector list.
PROFILE="${PROFILE-/models/qwen4exp-40x256-5090.prof}"
RELAXED="${RELAXED-0.9}"
PROMPT_CACHE="${PROMPT_CACHE-6}"
ROUTE_PRIOR="${ROUTE_PRIOR-}"
PREFILL_CHUNK="${PREFILL_CHUNK-auto:8192}"
PROFILE_SAVE="${PROFILE_SAVE-/data/expert-profile-learned.prof}"
PLE_IO="${PLE_IO-direct}"
SCRIPT_FILTER="${SCRIPT_FILTER-auto}"
CONN_CACHE_MIN_TOKENS="${CONN_CACHE_MIN_TOKENS-1024}"
CHECKPOINT_POOL_MIB="${CHECKPOINT_POOL_MIB-4160}"
CONN_CACHE_MIB="${CONN_CACHE_MIB-4096}"
CONN_CACHE_EVICTION="${CONN_CACHE_EVICTION-}"
KV_RESIDENT="${KV_RESIDENT-}"
ANSWER_ROOM="${ANSWER_ROOM-0}"
BASALT_ENV="${BASALT_ENV-}"
EXTRA_ARGS="${EXTRA_ARGS---control-vector-scaled /models/qwen4-35b-cvec.gguf:1.0,/models/qwen4-35b-cvec-dir2.gguf:1.0 --control-vector-layer-range 8 33 --cvec-mode project --cvec-combine separate}"
API_KEY="${API_KEY-}"
API_KEY_FILE="${API_KEY_FILE-}"

die() { printf 'qwen4: %s\n' "$*" >&2; exit 1; }

container_exists() {
    docker ps -a --format '{{.Names}}' | grep -Fx "$CONTAINER" >/dev/null
}

container_running() {
    docker ps --format '{{.Names}}' | grep -Fx "$CONTAINER" >/dev/null
}

start() {
    command -v docker >/dev/null || die "docker not found"
    docker image inspect "$IMAGE" >/dev/null 2>&1 || die "missing image $IMAGE (build it first)"
    [[ -f "$PACK" ]] || die "missing model pack $PACK"

    if container_running; then
        printf 'qwen4: already running (use restart to reload)\n'
        return 0
    fi
    if container_exists; then
        docker rm -f "$CONTAINER" >/dev/null
    fi

    mkdir -p "$CACHE_DIR"

    local args=(
        --host "$HOST"
        --port "$PORT"
        --gpu 0
        --max-running "$MAX_RUNNING"
        --max-context "$MAX_CONTEXT"
        --kv "$KV"
        --vision dynamic
        --drafter "$DRAFTER"
        --spec 8
        --suffix-draft 3
        --vram-reserve-mib "$VRAM_RESERVE_MIB"
        --ram-reserve-mib 2048
    )
    if [[ "$KV_POOL" == "off" ]]; then
        [[ "$MAX_RUNNING" -ge 2 ]] || die "KV_POOL=off needs MAX_RUNNING>=2"
        args+=(--no-kv-pool)
    fi
    if [[ -n "$EXP" ]]; then
        args+=(--exp "$EXP")
    fi
    if [[ -n "$PROFILE" ]]; then
        if [[ -f "$MODEL_DIR/$(basename "$PROFILE")" ]]; then
            args+=(--expert-profile "$PROFILE")
        else
            printf 'qwen4: WARNING: profile %s not found on host (%s/%s) — engine will auto-pick placement\n' \
                "$PROFILE" "$MODEL_DIR" "$(basename "$PROFILE")" >&2
        fi
    fi
    if [[ -n "$RELAXED" ]]; then
        args+=(--relaxed-drafting "$RELAXED")
    fi
    if [[ -n "$PROMPT_CACHE" ]]; then
        args+=(--prompt-cache "$PROMPT_CACHE")
    fi
    if [[ -n "$ROUTE_PRIOR" ]]; then
        args+=(--route-prior "$ROUTE_PRIOR")
    fi
    if [[ -n "$PREFILL_CHUNK" ]]; then
        args+=(--prefill "$PREFILL_CHUNK")
    fi
    if [[ -n "$PROFILE_SAVE" ]]; then
        args+=(--expert-profile-save "$PROFILE_SAVE")
    fi
    if [[ -n "$PLE_IO" ]]; then
        args+=(--ple-io "$PLE_IO")
    fi
    if [[ -n "$SCRIPT_FILTER" ]]; then
        args+=(--script-filter "$SCRIPT_FILTER")
    fi
    if [[ -n "$CONN_CACHE_MIB" ]]; then
        args+=(--conversation-cache-mib "$CONN_CACHE_MIB")
    fi
    if [[ -n "$CONN_CACHE_EVICTION" ]]; then
        args+=(--conversation-cache-eviction "$CONN_CACHE_EVICTION")
    fi
    if [[ -n "$KV_RESIDENT" ]]; then
        args+=(--kv-resident "$KV_RESIDENT")
    fi
    if [[ -n "$ANSWER_ROOM" ]]; then
        args+=(--answer-room "$ANSWER_ROOM")
    fi
    if [[ -n "$CONN_CACHE_MIN_TOKENS" ]]; then
        args+=(--conversation-cache-min-tokens "$CONN_CACHE_MIN_TOKENS")
    fi
    if [[ -n "$CHECKPOINT_POOL_MIB" ]]; then
        args+=(--checkpoint-pool-mib "$CHECKPOINT_POOL_MIB")
    fi
    if [[ -n "$EXTRA_ARGS" ]]; then
        local extra_flags
        read -ra extra_flags <<< "$EXTRA_ARGS"
        args+=("${extra_flags[@]}")
    fi
    if [[ -n "$API_KEY" ]]; then
        args+=(--api-key "$API_KEY")
    fi
    if [[ -n "$API_KEY_FILE" ]]; then
        args+=(--api-key-file "$API_KEY_FILE")
    fi

    # BASALT_ENV: comma-separated NAME=val pairs -> docker -e flags
    local env_args=() env_pairs p
    if [[ -n "$BASALT_ENV" ]]; then
        IFS=',' read -ra env_pairs <<< "$BASALT_ENV"
        for p in "${env_pairs[@]}"; do
            if [[ -n "$p" ]]; then
                env_args+=(-e "$p")
            fi
        done
    fi

    docker run -d \
        --name "$CONTAINER" \
        --gpus all \
        --network host \
        --ipc host \
        --cap-add SYS_NICE \
        --cap-add SYS_ADMIN \
        --ulimit memlock=-1:-1 \
        -v "$MODEL_DIR:/models:ro" \
        -v "$CACHE_DIR:/data" \
        "${env_args[@]}" \
        "$IMAGE" serve /models/$(basename "$PACK") \
            "${args[@]}" >/dev/null

    printf 'qwen4: started container %s (max-running=%s context=%s kv=%s pool=%s drafter=%s relaxed=%s profile=%s)\n' \
        "$CONTAINER" "$MAX_RUNNING" "$MAX_CONTEXT" "$KV" "$KV_POOL" "$DRAFTER" "${RELAXED:-off}" "${PROFILE:-auto}"
    printf 'qwen4: API http://127.0.0.1:%s (loading takes a bit; run ./qwen4.sh logs)\n' "$PORT"
}

stop() {
    if container_exists; then
        docker stop -t 30 "$CONTAINER" >/dev/null 2>&1 || true
        docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
        printf 'qwen4: stopped and removed %s\n' "$CONTAINER"
    else
        printf 'qwen4: no container %s\n' "$CONTAINER"
    fi
}

status() {
    if container_exists; then
        docker ps -a --filter "name=^/${CONTAINER}$" \
            --format 'container: {{.Names}}  state: {{.Status}}  image: {{.Image}}'
        if container_running; then
            if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/health" 2>/dev/null |
                grep -E '"loaded"[[:space:]]*:[[:space:]]*true' >/dev/null; then
                printf 'api:       up on http://127.0.0.1:%s\n' "$PORT"
            else
                printf 'api:       container up, server still loading or unhealthy\n'
            fi
        fi
    else
        printf 'qwen4: no container %s\n' "$CONTAINER"
    fi
}

case "${1:-start}" in
    start)   start ;;
    stop)    stop ;;
    restart) stop; start ;;
    status)  status ;;
    logs)    exec docker logs -f --tail 100 "$CONTAINER" ;;
    *)       die "usage: $0 {start|stop|restart|status|logs}" ;;
esac
