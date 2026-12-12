#!/usr/bin/env bash
# install.sh — one-shot installer for the Qwen4-35B-A3B Basalt serving stack.
#
# Usage:
#   ./install.sh                          build the pinned engine image, install, start
#   ./install.sh --mode load --image-tar stack.tar
#                                         load a prebuilt image instead of compiling
#   ./install.sh --prefix DIR             install location (default: ~/basalt-stack)
#   ./install.sh --port N                 API port (default: 18185)
#   ./install.sh --no-start               install only, do not launch
#   ./install.sh --install-host-tuning    also apply the optional host tuning (sudo)
#   ./install.sh --skip-verify            skip the pack sha256 verification
#   ./install.sh --dry-run                print the plan, change nothing
#
# Downloads (public, permissive — see README "Licenses"):
#   model pack   34.4 GB   Hugging Face jesdga/Qwen4-35B-A3B-Basalt (Apache-2.0)
#   engine       ~100 MB   github.com/jesdga95/basalt @ 35b7a4bb (MIT)
# Requires: Linux x86_64, Docker + NVIDIA container toolkit, an sm_120/121
# Blackwell GPU, >= 50 GB free disk, curl or wget, git (build mode).
set -euo pipefail

PREFIX="$HOME/basalt-stack"
MODE=build
IMAGE_TAR=""
PORT=18185
DO_HOST_TUNING=0
SKIP_VERIFY=0
DRY=0
DO_START=1

ENGINE_REPO="https://github.com/jesdga95/basalt.git"
ENGINE_SHA="35b7a4bb4291dcfa26a311eb4f254dc009988467"
IMAGE_TAG="basalt-qwen4:main-35b7a4bb"
CUDA_TAG="13.4.3"
CONTAINER="basalt-qwen4"
PACK_REPO="jesdga/Qwen4-35B-A3B-Basalt"
PACK_FILE="Qwen4-35B-A3B-NVFP4.basalt"
PACK_URL="https://huggingface.co/${PACK_REPO}/resolve/main/${PACK_FILE}"
PACK_SHA256="09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die()  { printf 'install: ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf 'install: %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --mode)                MODE="${2:-}"; shift 2 ;;
    --image-tar)           IMAGE_TAR="${2:-}"; shift 2 ;;
    --prefix)              PREFIX="${2:-}"; shift 2 ;;
    --port)                PORT="${2:-}"; shift 2 ;;
    --no-start)            DO_START=0; shift ;;
    --install-host-tuning) DO_HOST_TUNING=1; shift ;;
    --skip-verify)         SKIP_VERIFY=1; shift ;;
    --dry-run)             DRY=1; shift ;;
    -h|--help)             sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                     die "unknown option: $1 (see --help)" ;;
  esac
done
{ [ "$MODE" = build ] || [ "$MODE" = load ]; } || die "--mode must be build|load"
if [ "$MODE" = load ] && [ -z "$IMAGE_TAR" ]; then die "--mode load needs --image-tar PATH"; fi

# ---------------- 1. preflight ----------------
info "=== 1/7 preflight ==="
[ "$(uname -s)" = Linux ] || die "Linux only (got $(uname -s))"
[ "$(uname -m)" = x86_64 ] || info "warning: x86_64 expected (got $(uname -m)) — the pinned image/build path assumes it"
command -v docker >/dev/null 2>&1 || die "docker not found — install Docker + the NVIDIA container toolkit first (README: Prerequisites)"
command -v git >/dev/null 2>&1 || [ "$MODE" = load ] || die "git not found (needed for --mode build)"
if [ "$DRY" -eq 0 ]; then
  docker info >/dev/null 2>&1 || die "docker daemon not reachable (permissions? add your user to the docker group)"
  command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi not found — install the NVIDIA driver (580+ branch) first"
  gpu_name="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1 || true)"
  gpu_cap="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -1 || true)"
  info "GPU: ${gpu_name:-unknown} (compute_cap ${gpu_cap:-unknown})"
  case "${gpu_cap:-}" in
    12.0|12.1) : ;;
    "")
      case "$gpu_name" in
        *"RTX 50"*|*"RTX PRO 600"*|*"RTX PRO 500"*|*"RTX PRO 450"*|*GB20*) info "compute_cap query unsupported; name suggests Blackwell — proceeding" ;;
        *) die "cannot verify Blackwell (gpu name: ${gpu_name:-unknown})" ;;
      esac ;;
    *) die "Basalt requires Blackwell sm_120/sm_121 (RTX 50xx / RTX PRO / GB20x); got compute_cap $gpu_cap" ;;
  esac
  docker_info_out="$(docker info 2>/dev/null || true)"
  case "$docker_info_out" in
    *[Nn]vidia*) : ;;
    *) info "warning: no 'nvidia' runtime in docker info — is the NVIDIA container toolkit installed and registered?" ;;
  esac
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"; then
    die "a container named '$CONTAINER' already exists — remove it (docker rm -f $CONTAINER) or stop this install and rename via CONTAINER=... env"
  fi
  avail="$(df -BG "$HOME" 2>/dev/null | awk 'NR==2 {gsub("G","",$4); print $4}' || true)"
  if [ -n "$avail" ] && [ "$avail" -lt 50 ]; then
    die "only ~${avail} GB free at $HOME — need >= 50 GB (pack 34.4 + image ~6 + build base ~4)"
  fi
fi
info "plan: pack-> $PREFIX/models, wrapper+profile-> $PREFIX, engine image $IMAGE_TAG ($MODE), port $PORT"

# ---------------- 2. layout + configs ----------------
info "=== 2/7 layout + config ==="
install_configs() {
  info "installing wrapper + profile + Dockerfile into $PREFIX"
  [ "$DRY" -eq 1 ] && return 0
  mkdir -p "$PREFIX/models" "$PREFIX/cache" "$PREFIX/src"
  cp "$HERE/config/qwen4.sh" "$PREFIX/qwen4.sh"
  chmod +x "$PREFIX/qwen4.sh"
  cp "$HERE/config/models/qwen4exp-40x256-5090.prof" "$PREFIX/models/"
  cp "$HERE/config/Dockerfile.qwen4" "$PREFIX/src/Dockerfile.qwen4"
}
install_configs

# ---------------- 3. model pack ----------------
info "=== 3/7 model pack (34.4 GB) ==="
download_pack() {
  local dest="$PREFIX/models/$PACK_FILE"
  if [ -f "$dest" ]; then
    info "pack already present at $dest — reusing (delete it to force a fresh download)"
    return 0
  fi
  info "downloading (resumable): $PACK_URL"
  [ "$DRY" -eq 1 ] && return 0
  if command -v curl >/dev/null 2>&1; then
    curl -L -C - --retry 3 -o "$dest.part" "$PACK_URL" && mv "$dest.part" "$dest"
  elif command -v wget >/dev/null 2>&1; then
    wget -c -O "$dest.part" "$PACK_URL" && mv "$dest.part" "$dest"
  else
    die "need curl or wget to download the pack"
  fi
}
verify_pack() {
  if [ "$SKIP_VERIFY" -eq 1 ]; then info "sha256 verification skipped (--skip-verify)"; return 0; fi
  local dest="$PREFIX/models/$PACK_FILE"
  [ -f "$dest" ] || return 0
  info "verifying sha256 (34 GB — about a minute)..."
  [ "$DRY" -eq 1 ] && return 0
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$dest" | cut -d' ' -f1)"
  else
    actual="$(shasum -a 256 "$dest" | cut -d' ' -f1)"
  fi
  [ "$actual" = "$PACK_SHA256" ] || die "pack sha256 mismatch — got $actual, want $PACK_SHA256 (delete the file and re-download)"
  info "pack sha256 OK"
}
download_pack
verify_pack

# ---------------- 4. engine image ----------------
info "=== 4/7 engine image ($MODE mode) ==="
if [ "$MODE" = build ]; then
  build_image() {
    info "building $IMAGE_TAG from $ENGINE_REPO @ ${ENGINE_SHA:0:8} (CUDA_TAG=$CUDA_TAG)"
    [ "$DRY" -eq 1 ] && return 0
    if [ ! -d "$PREFIX/src/.git" ]; then
      git clone --quiet "$ENGINE_REPO" "$PREFIX/src"
    fi
    git -C "$PREFIX/src" checkout --quiet "$ENGINE_SHA"
    cp "$HERE/config/Dockerfile.qwen4" "$PREFIX/src/Dockerfile.qwen4"
    docker build -f "$PREFIX/src/Dockerfile.qwen4" --build-arg CUDA_TAG="$CUDA_TAG" -t "$IMAGE_TAG" "$PREFIX/src"
    # NOTE: main's --version string still prints v0.7.3 (never bumped upstream);
    # the image tag/sha is the identity.
  }
  build_image
else
  load_image() {
    info "loading image from $IMAGE_TAR"
    [ "$DRY" -eq 1 ] && return 0
    [ -f "$IMAGE_TAR" ] || die "image tar not found: $IMAGE_TAR"
    docker load < "$IMAGE_TAR"
  }
  load_image
fi
if [ "$DRY" -eq 0 ]; then
  docker image inspect "$IMAGE_TAG" >/dev/null 2>&1 || die "image $IMAGE_TAG not present after $MODE"
fi

# ---------------- 5. start ----------------
info "=== 5/7 start ==="
start_server() {
  if [ "$DO_START" -ne 1 ]; then info "--no-start: skipping launch (start later: $PREFIX/qwen4.sh start)"; return 0; fi
  info "starting server: MODEL_DIR=$PREFIX/models CACHE_DIR=$PREFIX/cache PORT=$PORT"
  [ "$DRY" -eq 1 ] && return 0
  MODEL_DIR="$PREFIX/models" CACHE_DIR="$PREFIX/cache" IMAGE="$IMAGE_TAG" PORT="$PORT" "$PREFIX/qwen4.sh" start
}
start_server

# ---------------- 6. smoke test ----------------
info "=== 6/7 smoke test ==="
smoke_test() {
  if [ "$DO_START" -ne 1 ]; then info "skipped (--no-start)"; return 0; fi
  info "polling http://127.0.0.1:$PORT/health (model load: ~10-60 s depending on disk)"
  [ "$DRY" -eq 1 ] && return 0
  local i health code
  for i in $(seq 1 60); do
    sleep 3
    health="$(curl -s -m 5 "http://127.0.0.1:$PORT/health" 2>/dev/null || true)"
    case "$health" in
      *'"loaded": true'*)
        code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/v1/models" 2>/dev/null || true)"
        if [ "$code" = 200 ]; then
          info "SMOKE TEST PASSED: /health loaded=true, /v1/models 200"
          return 0
        fi ;;
    esac
  done
  die "server not healthy after 180 s — inspect: $PREFIX/qwen4.sh logs   (or: docker logs $CONTAINER)"
}
smoke_test

# ---------------- 7. host tuning (optional) ----------------
info "=== 7/7 host tuning ==="
host_tuning() {
  if [ "$DO_HOST_TUNING" -ne 1 ]; then
    info "host tuning NOT applied (optional; stack works without it). Manual install:"
    info "  sudo cp host-tuning/sysctl/*.conf /etc/sysctl.d/ && sudo sysctl --system"
    info "  sudo cp host-tuning/modprobe/*.conf /etc/modprobe.d/   (options apply at next module load/reboot)"
    return 0
  fi
  info "applying host tuning (sudo; existing files backed up with .bak-kit)"
  [ "$DRY" -eq 1 ] && return 0
  local f b
  for f in "$HERE"/host-tuning/sysctl/*.conf; do
    b="/etc/sysctl.d/$(basename "$f")"
    [ -f "$b" ] && sudo cp -a "$b" "$b.bak-kit"
    sudo cp "$f" "$b"
  done
  for f in "$HERE"/host-tuning/modprobe/*.conf; do
    b="/etc/modprobe.d/$(basename "$f")"
    [ -f "$b" ] && sudo cp -a "$b" "$b.bak-kit"
    sudo cp "$f" "$b"
  done
  sudo sysctl --system >/dev/null
  info "host tuning applied (sysctls live; modprobe options apply at next module load/reboot)"
  info "note: 99-zram.conf assumes a zram swap device; on systems without it the swappiness value is harmless"
}
host_tuning

printf '\n'
info "=============================================="
info " stack installed at: $PREFIX"
info " API:                http://127.0.0.1:$PORT/v1 (OpenAI-compatible)"
info " web console:        http://127.0.0.1:$PORT/"
info " controls:           $PREFIX/qwen4.sh {start|stop|restart|status|logs}"
info " security note:      the API binds 0.0.0.0 with NO key by default —"
info "                     set API_KEY_FILE (or API_KEY) before exposing it,"
info "                     or restrict the port with your firewall."
info " autostart:          container restart policy is 'no' (deliberate)."
info "                     docker update --restart unless-stopped $CONTAINER  (optional)"
info "=============================================="