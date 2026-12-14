#!/usr/bin/env bash
# Qwen4-35B-A3B / Basalt v0.7.3 container control.
#
#   ./qwen4.sh start     launch the server on 127.0.0.1:18185
#   ./qwen4.sh stop      stop and remove the container
#   ./qwen4.sh restart   stop, then start
#   ./qwen4.sh status    container state + API health
#   ./qwen4.sh logs      follow the server log
#
# Model pack: /home/goose/models/qwen4-basalt/Qwen4-35B-A3B-NVFP4.basalt
# Image:      basalt-qwen4:main-cvec-separate (DEFAULT since 2026-12-13 — e98ded51
#             + cvec-combine patch, pair-capable; revert: IMAGE=basalt-qwen4:main-e98ded51
#             or IMAGE=basalt-qwen4:0.7.3 ./qwen4.sh restart; the 128-slot experiment
#             (main-128slot) was rejected 2026-12-13: 4x slower aggregate + burst crashes)
#
# Tunables (environment):
#   HOST=0.0.0.0 PORT=18185 MAX_CONTEXT=1048576 KV=nvfp4
#   MAX_RUNNING=4 KV_POOL=on VRAM_RESERVE_MIB=700 DRAFTER=dflash2 ROUTE_PRIOR=off
#   EXP=name=value[,name=value]   extra --exp experiment switches
#   PROFILE=path                  --expert-profile placement profile, as seen
#                                 inside the container.  DEFAULT since 2026-12-11:
#                                 /models/qwen4exp-40x256-5090.prof (the 5090
#                                 recipe — duelled identical to auto-pick within
#                                 noise, added by request; guarded: falls back
#                                 to auto-pick with a warning if the file is
#                                 missing).  PROFILE= (empty) disables it.
#   RELAXED=v                     --relaxed-drafting v, affects SAMPLED requests
#                                 (temp > 0) only.  DEFAULT since 2026-12-11: 0.9
#                                 — measured +7.5% decode on 9-run sampled probes
#                                 at engine defaults (t=2.1-2.3, borderline, NOT
#                                 yet replicated; LOSSY: drafts with target prob
#                                 >= v are kept even when the target drew
#                                 differently, so output quality is unmeasured
#                                 and the distribution shifts slightly).
#                                 RELAXED= (empty) restores strict drafting.
#   PLE_IO=path                   --ple-io (ram|direct).  DEFAULT direct since
#                                 2026-12-12 (Phase-1 A/B: speed-neutral within
#                                 noise, greedy md5 identical, frees the ~10.7
#                                 GiB page-locked n-gram table — the box runs
#                                 RAM-tight).  PLE_IO=ram restores the old
#                                 behavior; PLE_IO= (explicit empty) omits the
#                                 flag — engine default is direct.
#   SCRIPT_FILTER=v               --script-filter (auto|ban-cjk|...).  DEFAULT
#                                 auto since 2026-12-12 (Phase-1: no speed
#                                 regression, zero hot-path cost when unhit;
#                                 mitigates stray-CJK / foreign-script agent
#                                 failures, issue #1638).  Empty = off.
#   CONN_CACHE_MIB=N              --conversation-cache-mib.  DEFAULT 4096 (the
#                                 previous hardcoded value).  Empty = omit the
#                                 flag (engine default 0 = conversation cache
#                                 off).
#   CONN_CACHE_EVICTION=mode      --conversation-cache-eviction (lru|value).
#                                 DEFAULT lru (engine).  Empty = omit.
#   KV_RESIDENT=N                 --kv-resident N: KV cells/layer kept in VRAM
#                                 (min 20480), rest pinned in RAM; freed VRAM
#                                 goes to the expert cache; output bitwise
#                                 identical for nvfp4.  DEFAULT off (empty).
#   ANSWER_ROOM=v                 --answer-room v: output tokens reserved for
#                                 closing the thinking and the answer.  Engine
#                                 default auto = quarter of the cap (min 512,
#                                 max half).  DEFAULT 0 since 2026-12-14 —
#                                 Jrod 1M-QSA-collapse fix (commit da3e100cf3):
#                                 auto interrupted generation at token 176 to
#                                 re-serialize deep-context token IDs over
#                                 stdin CSV (+146..+928 ms per request); an
#                                 explicit 0 opts out.  Empty = omit the flag
#                                 (engine default auto).
#   BASALT_ENV="NAME=val,..."     comma-separated engine ENV vars passed through
#                                 as docker -e (e.g. BASALT_I8_RASTER=0,
#                                 BASALT_QSA_UNION_CAP=4096).  DEFAULT none.
#   EXTRA_ARGS="flags..."         whitespace-split EXTRA engine flags appended
#                                 at the END of the engine argv (later-flag-wins
#                                 override semantics).  Values with spaces
#                                 unsupported; unknown flag = engine exit 2 at
#                                 parse.  File-writing flags must target /data.
#                                 DEFAULT none (argv identical to pre-knob).
#                                 Phase-4 recommended set (observability worker):
#                                 "--gap-warnings all --trace-ring 60
#                                 --trace-gap-ms 200 --trace-dir /data/basalt-traces
#                                 --decode-timing"
#   API_KEY=key                   --api-key *** key gates /v1/* (Authorization:
#                                 Bearer *** or x-api-key; 401 JSON otherwise;
#                                 /health, /api/health and the static web console
#                                 stay open).  Command-line-only engine setting
#                                 (config files reject it).  WARNING: argv is
#                                 visible in docker inspect/ps — prefer
#                                 API_KEY_FILE for production.  DEFAULT none.
#   API_KEY_FILE=containerpath    --api-key-file: engine reads the key from the
#                                 FIRST LINE of the file (keeps it out of the
#                                 process list).  NOT with API_KEY (engine
#                                 rejects the pair).  The file must exist inside
#                                 the container: put it in ~/.cache/basalt-qwen4/
#                                 (mounted as /data) and pass /data/<name>.
#                                 DEFAULT none.
#
# DRAFTER: the pack's speculative drafter — dflash2 (default; the block
# drafter bundled in the pack, which stock 0.7.3 already auto-picks on a
# single card), dmtp (needs a dmtp section — this pack has none), or mtp
# (MTP-only drafting). NOTE: the df2_max_t / df2_solo_policy / q80p_2048
# tuning switches from Maxrio9's 585+ tok/s RTX 5090 recipe exist only in
# their fork (Maxrio9/basalt, qwen4-nvfp4-rtx5090 branch); passing them
# through EXP here is a no-op on stock 0.7.3.
#
# KV_POOL=off gives each slot its own full MAX_CONTEXT reservation
# (requires MAX_RUNNING >= 2). The engine still backs KV cells on demand:
# VRAM is shared elastically with the expert cache, so it does not
# preallocate the whole reservation at startup.

set -euo pipefail

IMAGE="${IMAGE:-basalt-qwen4:main-cvec-separate}"   # pair-capable image (main e98ded51 + cvec-combine patch) DEFAULT since 2026-12-13; 128-slot experiment (main-128slot) rejected 2026-12-13: 4x slower aggregate + burst crashes at slot-64 boundary
CONTAINER="${CONTAINER:-basalt-qwen4}"
MODEL_DIR="${MODEL_DIR:-/home/goose/models/qwen4-basalt}"
PACK="${PACK:-$MODEL_DIR/Qwen4-35B-A3B-NVFP4.basalt}"
CACHE_DIR="${CACHE_DIR:-/home/goose/.cache/basalt-qwen4}"
HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-18185}"
MAX_CONTEXT="${MAX_CONTEXT:-1048576}"
MAX_RUNNING="${MAX_RUNNING:-64}"                                  # 64 = engine ceiling (qwen4exp kMaxBatchSlots=64, verify_kernels.hpp; >64 dies at arg validation) — standing default per user directive 2026-12-13 ("always start at 64"); was 4 (2026-12-12 latency-posture preference)
KV="${KV:-nvfp4}"
KV_POOL="${KV_POOL:-on}"
VRAM_RESERVE_MIB="${VRAM_RESERVE_MIB:-700}"
EXP="${EXP:-}"
DRAFTER="${DRAFTER:-dflash2}"
# NOTE: the knobs below use ${VAR-default} (NOT ${VAR:-default}), so an explicit
# empty value means "off/strict/auto" as documented; UNSET still gets the default.
# (Fixed 2026-12-12: the colon form silently defeated every "empty = off" comment.)
PROFILE="${PROFILE-/models/qwen4exp-40x256-5090.prof}"   # 5090 recipe; empty = engine auto-picks
RELAXED="${RELAXED-0.9}"                                   # sampled-request draft relaxation; empty = strict
PROMPT_CACHE="${PROMPT_CACHE-6}"                                   # conversation checkpoints (~118 MiB RAM each); empty = read every prompt from start
ROUTE_PRIOR="${ROUTE_PRIOR-}"                                    # DEFAULT OFF since 2026-12-12 (rp-ab verdict: no speed gain, quality flat, lossy+nondeterministic); ROUTE_PRIOR=3 restores the old bias (range 0-16)
PREFILL_CHUNK="${PREFILL_CHUNK-auto:8192}"                        # prompt chunk size (auto:8192|auto:16384|auto:32768|tokens); empty = engine auto
PROFILE_SAVE="${PROFILE_SAVE-/data/expert-profile-learned.prof}"  # learned expert placement, container path; empty = off
PLE_IO="${PLE_IO-direct}"                                      # --ple-io (ram|direct); ADOPTED 2026-12-12 Phase-1 (speed-neutral, greedy md5 identical, frees the ~10.7 GiB page-lock); explicit empty = omit flag
SCRIPT_FILTER="${SCRIPT_FILTER-auto}"                           # --script-filter (auto|ban-cjk|...); ADOPTED 2026-12-12 Phase-1 (no regression, zero hot-path cost); empty = off
CONN_CACHE_MIB="${CONN_CACHE_MIB-4096}"                            # conversation-cache-mib (previous hardcoded 4096); empty = omit flag (engine default 0 = cache off)
CONN_CACHE_EVICTION="${CONN_CACHE_EVICTION-}"                      # conversation-cache eviction mode (lru|value); empty = omit
KV_RESIDENT="${KV_RESIDENT-}"                                      # --kv-resident N (KV cells/layer in VRAM, min 20480); empty = omit
ANSWER_ROOM="${ANSWER_ROOM-0}"                                     # --answer-room N; DEFAULT 0 since 2026-12-14 (Jrod 1M-QSA-collapse fix, commit da3e100cf3: auto re-serializes deep-context token IDs mid-generation); empty = omit (engine default auto)
BASALT_ENV="${BASALT_ENV-}"                                        # comma-separated NAME=val engine env passthrough as docker -e flags
EXTRA_ARGS="${EXTRA_ARGS---control-vector-scaled /models/qwen4-35b-cvec.gguf:1.0,/models/qwen4-35b-cvec-dir2.gguf:1.0 --control-vector-layer-range 8 33 --cvec-mode project --cvec-combine separate}"   # STANDING DOSE: SC117/cxfcxf rank-2 pair @1.0 (layers 8-33, separate combine) per user directive 2026-12-13; needs main-cvec-separate image (new default); empty (EXTRA_ARGS=) = off/stock; appended LAST (override semantics)
API_KEY="${API_KEY-}"                                              # --api-key *** (argv-visible in docker inspect/ps; prefer API_KEY_FILE); empty = none
API_KEY_FILE="${API_KEY_FILE-}"                                    # --api-key-file container path (first line = key; file must live under CACHE_DIR -> /data); NOT with API_KEY; empty = none

die() { printf 'qwen4: %s\n' "$*" >&2; exit 1; }

container_exists() {
    docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER"
}

container_running() {
    docker ps --format '{{.Names}}' | grep -qx "$CONTAINER"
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
            if curl -fsS --max-time 2 "http://127.0.0.1:$PORT/v1/models" >/dev/null 2>&1; then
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