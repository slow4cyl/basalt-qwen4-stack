#!/usr/bin/env bash
# install.sh — one-shot installer for the Qwen4-35B-A3B Basalt serving stack.
#
# Usage:
#   ./install.sh                          install the qualified Y preset
#   ./install.sh --variant p24            experimental Basalt v0.8.0 in ~/basalt-stack-p24
#   ./install.sh --mode load --image-tar stack.tar
#                                         load a prebuilt image instead of compiling
#   ./install.sh --prefix DIR             install location (default: ~/basalt-stack)
#   ./install.sh --port N                 API port (default: 18185)
#   ./install.sh --no-start               install only, do not launch
#   ./install.sh --install-host-tuning    also apply the optional host tuning (sudo)
#   ./install.sh --skip-verify            skip the pack sha256 verification
#   ./install.sh --dry-run                print the plan, change nothing
#
# Downloads (see VERSIONS.md for pins and licenses):
#   model pack   34.4 GB   Hugging Face jesdga/Qwen4-35B-A3B-Basalt (Apache-2.0)
#   engine       ~100 MB   github.com/jesdga95/basalt @ e98ded51 or v0.8.0 (MIT)
#   cvec vectors  428 KB   github.com/cxfcxf/qwen4-35b-cvec (Apache-2.0)
# Requires: Linux x86_64, Docker + NVIDIA container toolkit, an sm_120/121
# Blackwell GPU, >= 50 GiB free disk, curl, git + python3.11 (build mode).
set -euo pipefail

PREFIX=""
VARIANT=stable
MODE=build
IMAGE_TAR=""
PORT=18185
DO_HOST_TUNING=0
SKIP_VERIFY=0
DRY=0
DO_START=1

ENGINE_REPO="https://github.com/jesdga95/basalt.git"
ENGINE_SHA="e98ded51ac173551e9512fbaabc67fb7473f9b80"
IMAGE_TAG="basalt-qwen4:perf-p2b4"
CUDA_TAG="13.4.3"
BUILD_JOBS=16
PACK_REPO="jesdga/Qwen4-35B-A3B-Basalt"
PACK_FILE="Qwen4-35B-A3B-NVFP4.basalt"
PACK_URL="https://huggingface.co/${PACK_REPO}/resolve/main/${PACK_FILE}"
PACK_SHA256="09bc931b1a7b8e2544fcc2b9d8c567f72e778fd4b4cbad0d7c21f7a74e3d07c0"
# Standing refusal-dose: SC117/cxfcxf rank-2 pair (Apache-2.0), sha256-verified.
CVEC_VEC_BASE="https://raw.githubusercontent.com/cxfcxf/qwen4-35b-cvec/main/vectors"
CVEC_VEC1="qwen4-35b-cvec.gguf"
CVEC_VEC1_SHA256="eba9e50324261b8769ac177c40e49f6af7c00c817f61d5835ff956f59f30c515"
CVEC_VEC2="qwen4-35b-cvec-dir2.gguf"
CVEC_VEC2_SHA256="419463e46f6177a1315fe55ace1e6b72addc705481cca2e898bd70d82cc93e8a"
CVEC_PATCH="config/patches/cvec-separate"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die()  { printf 'install: ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf 'install: %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --variant)             VARIANT="${2:-}"; shift 2 ;;
    --mode)                MODE="${2:-}"; shift 2 ;;
    --image-tar)           IMAGE_TAR="${2:-}"; shift 2 ;;
    --prefix)              PREFIX="${2:-}"; [ -n "$PREFIX" ] || die "missing prefix"; shift 2 ;;
    --port)                PORT="${2:-}"; shift 2 ;;
    --no-start)            DO_START=0; shift ;;
    --install-host-tuning) DO_HOST_TUNING=1; shift ;;
    --skip-verify)         SKIP_VERIFY=1; shift ;;
    --dry-run)             DRY=1; shift ;;
    -h|--help)             sed -n '2,/^set -/ { /^set -/!p; }' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                     die "unknown option: $1 (see --help)" ;;
  esac
done
case "$VARIANT" in
  stable)
    PREFIX="${PREFIX:-$HOME/basalt-stack}"
    CONTAINER="${CONTAINER:-basalt-qwen4}"
    ;;
  p24)
    PREFIX="${PREFIX:-$HOME/basalt-stack-p24}"
    CONTAINER="${CONTAINER:-basalt-qwen4-p24}"
    ENGINE_SHA=bb70ebecd4fa0a0413aceaa42922f36b3fe810b7
    IMAGE_TAG=basalt-qwen4:p24-0.8.0
    BUILD_JOBS=8
    info "Experimental P24 on Basalt v0.8.0. Output can differ, especially after long prompts. See docs/P24.md."
    ;;
  *) die "--variant must be stable or p24" ;;
esac
{ [ "$MODE" = build ] || [ "$MODE" = load ]; } || die "--mode must be build|load"
if [ "$MODE" = load ] && [ -z "$IMAGE_TAR" ]; then die "--mode load needs --image-tar PATH"; fi

[[ -n "$PREFIX" && "$PREFIX" != / ]] || die "choose a non-root installation directory"
[[ "$PORT" =~ ^[1-9][0-9]{0,4}$ && "$PORT" -le 65535 ]] || die "expected port 1 to 65535"
[[ "$PREFIX" = /* ]] || PREFIX="$PWD/$PREFIX"
if [ -f "$PREFIX/.stack-variant" ]; then
  [[ "$(<"$PREFIX/.stack-variant")" == "$VARIANT" ]] || die "different variant already installed here. Choose another --prefix"
elif [ "$VARIANT" = p24 ] && { [ -e "$PREFIX/start-stack.sh" ] || [ -e "$PREFIX/qwen4.sh" ]; }; then
  die "existing installation detected. Choose a separate P24 --prefix"
fi
# ---------------- 1. preflight ----------------
info "=== 1/7 preflight ==="
[ "$(uname -s)" = Linux ] || die "Linux only (got $(uname -s))"
[ "$(uname -m)" = x86_64 ] || info "warning: x86_64 expected (got $(uname -m)) — the pinned image/build path assumes it"
command -v curl >/dev/null || die "curl is required"
[ "$DRY" -eq 1 ] || command -v docker >/dev/null 2>&1 || die "docker not found — install Docker + the NVIDIA container toolkit first (README: Quick start)"
command -v git >/dev/null 2>&1 || [ "$MODE" = load ] || die "git not found (needed for --mode build)"
if [ "$MODE" = build ]; then
  python3 -c 'import tomllib' >/dev/null 2>&1 || die "Python 3.11+ is required to generate the Basalt flags"
fi
command -v sha256sum >/dev/null || command -v shasum >/dev/null || die "need sha256sum or shasum"
if [ "$DRY" -eq 0 ]; then
  docker info >/dev/null 2>&1 || die "docker daemon not reachable (permissions? add your user to the docker group)"
  command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi not found — install the stock NVIDIA driver userspace first (580+ branch; README: Quick start)"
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
  if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -Fx "$CONTAINER" >/dev/null; then
    die "a container named '$CONTAINER' already exists — inspect it first or choose a new CONTAINER and --port"
  fi
  if [ "$DO_START" -eq 1 ]; then
    other=basalt-qwen4-p24
    [ "$VARIANT" = stable ] || other=basalt-qwen4
    if docker ps --format '{{.Names}}' | grep -Fxq "$other"; then
      die "stop $other before starting a second large model on one GPU, or use --no-start"
    fi
  fi
  avail="$(df -BG "$HOME" 2>/dev/null | awk 'NR==2 {gsub("G","",$4); print $4}' || true)"
  if [ -n "$avail" ] && [ "$avail" -lt 50 ]; then
    die "only ~${avail} GB free at $HOME — need >= 50 GB (pack 34.4 + image ~6 + build base ~4)"
  fi
fi
info "variant $VARIANT, container $CONTAINER, upstream $ENGINE_SHA"
info "plan: pack + cvec vectors -> $PREFIX/models, wrapper+profile-> $PREFIX, engine image $IMAGE_TAG ($MODE, separate control vectors + four-row DFlash2), port $PORT"

# ---------------- 2. layout + configs ----------------
info "=== 2/7 layout + config ==="
install_configs() {
  info "installing wrapper + profile into $PREFIX"
  [ "$DRY" -eq 1 ] && return 0
  mkdir -p "$PREFIX/models" "$PREFIX/cache" "$PREFIX/src"
  printf '%s\n' "$VARIANT" > "$PREFIX/.stack-variant"
  cp "$HERE/config/qwen4.sh" "$PREFIX/qwen4.sh"
  chmod +x "$PREFIX/qwen4.sh"
  cp "$HERE/config/models/qwen4exp-40x256-5090.prof" "$PREFIX/models/"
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
  curl -fL -C - --retry 3 -o "$dest.part" "$PACK_URL"
  mv "$dest.part" "$dest"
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

# ---------------- 3b. cvec pair vectors + generated launcher ----------------
CVEC_OK=0
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}
cvec_fetch() {
  # $1 filename, $2 expected sha256. Non-fatal by design: on failure the
  # generated launcher starts stock instead (the wrapper default references
  # the vector files; a missing file would die at engine arg validation).
  local f="$1" want="$2" dest="$PREFIX/models/$1" got
  if [ "$DRY" -eq 1 ]; then info "[dry-run] would verify or download $f"; return 0; fi
  if [ -f "$dest" ]; then
    got="$(sha256_of "$dest")"
    if [ "$got" = "$want" ]; then info "cvec vector $f already present (sha256 OK)"; return 0; fi
    info "cvec vector $f present but sha256 mismatch — re-downloading"
  fi
  info "downloading cvec vector: $f"
  curl -sfL --retry 3 -o "$dest.part" "$CVEC_VEC_BASE/$f" || { rm -f "$dest.part"; return 1; }
  got="$(sha256_of "$dest.part")"
  if [ "$got" != "$want" ]; then info "cvec vector $f sha256 mismatch after download"; rm -f "$dest.part"; return 1; fi
  mv "$dest.part" "$dest" || return 1
  info "cvec vector $f sha256 OK"
}
generate_launcher() {
  info "generating start-stack.sh launcher"
  [ "$DRY" -eq 1 ] && return 0
  {
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail'
    printf 'export MODEL_DIR=%q CACHE_DIR=%q IMAGE=%q PORT=%q CONTAINER=%q\n' \
      "$PREFIX/models" "$PREFIX/cache" "$IMAGE_TAG" "$PORT" "$CONTAINER"
    if [ "$CVEC_OK" -ne 1 ]; then
      printf '%s\n' '# Vector downloads failed verification. Start without them.' 'export EXTRA_ARGS=""'
    fi
    printf 'exec %q "$@"\n' "$PREFIX/qwen4.sh"
  } > "$PREFIX/start-stack.sh"
  chmod +x "$PREFIX/start-stack.sh"
}
if cvec_fetch "$CVEC_VEC1" "$CVEC_VEC1_SHA256" && cvec_fetch "$CVEC_VEC2" "$CVEC_VEC2_SHA256"; then
  CVEC_OK=1
else
  info "WARNING: cvec pair vectors unavailable — start-stack.sh will start STOCK (no dose)."
  info "Re-run the installer after fixing downloads to regenerate the launcher with both verified vectors."
fi
generate_launcher

# ---------------- 4. engine image ----------------
info "=== 4/7 engine image ($MODE mode) ==="
if [ "$MODE" = build ]; then
  build_image() {
    info "building $IMAGE_TAG from $ENGINE_REPO @ ${ENGINE_SHA:0:8} + separate vectors + four-row DFlash2 (CUDA_TAG=$CUDA_TAG)"
    [ "$DRY" -eq 1 ] && return 0
    if [ "$VARIANT" = p24 ]; then
      if [ ! -d "$PREFIX/src/.git" ]; then
        git -c core.autocrlf=false clone --quiet --depth 1 --branch v0.8.0 "$ENGINE_REPO" "$PREFIX/src"
      fi
      python3 -B "$HERE/scripts/prepare-p24.py" "$PREFIX/src"
      (cd "$PREFIX/src" && python3 -B tools/flags/gen.py --check)
    else
      if [ ! -d "$PREFIX/src/.git" ]; then
        git clone --quiet "$ENGINE_REPO" "$PREFIX/src"
      fi
      git -C "$PREFIX/src" checkout --quiet "$ENGINE_SHA"
      # cvec-separate patch: rank-2 control-vector combine (--cvec-combine separate),
      # required by the standing dose. Anchor-guarded apply script (fails loudly on
      # a drifted tree) + flag-table regeneration via the tree's own tools/flags/gen.py.
      if grep -q "int cvec_combine" "$PREFIX/src/include/basalt/models/qwen4exp/options.hpp" 2>/dev/null; then
        info "checking previously patched source"
        ( cd "$PREFIX/src" && python3 tools/flags/gen.py --check ) || die "incomplete patch in $PREFIX/src; use a clean source checkout"
        cmp -s "$HERE/$CVEC_PATCH/cvec.cu" "$PREFIX/src/src/models/qwen4exp/kernels/cvec.cu" || die "different cvec.cu in $PREFIX/src; inspect local edits or use a clean source checkout"
      else
        info "applying cvec-separate patch"
        ( cd "$PREFIX/src" && python3 "$HERE/$CVEC_PATCH/apply-cvec-separate.py" )
      fi
      local draft="$HERE/config/patches/dflash2-5090.patch"
      if git -C "$PREFIX/src" apply --check "$draft" 2>/dev/null; then
        info "applying four-row DFlash2 patch"
        git -C "$PREFIX/src" apply "$draft"
      elif ! git -C "$PREFIX/src" apply --reverse --check "$draft" 2>/dev/null; then
        die "DFlash2 source differs from the pinned revision. Inspect $PREFIX/src or choose a fresh --prefix."
      fi
      info "checking the 13 patched files against the tested build"
      (cd "$PREFIX/src" && python3 tools/flags/gen.py --check &&
        if command -v sha256sum >/dev/null; then
          sha256sum --check "$HERE/config/patches/engine.sha256"
        else
          shasum -a 256 --check "$HERE/config/patches/engine.sha256"
        fi) || die "patched source verification failed"
    fi
    # Keep the source tree clean. Both variants use the same CUDA toolchain.
    docker build -f "$HERE/config/Dockerfile.qwen4" --build-arg CUDA_TAG="$CUDA_TAG" \
      --build-arg BUILD_JOBS="$BUILD_JOBS" -t "$IMAGE_TAG" "$PREFIX/src"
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
  if [ "$DO_START" -ne 1 ]; then info "--no-start: skipping launch (start later: $PREFIX/start-stack.sh start)"; return 0; fi
  info "starting server: MODEL_DIR=$PREFIX/models CACHE_DIR=$PREFIX/cache PORT=$PORT"
  [ "$DRY" -eq 1 ] && return 0
  "$PREFIX/start-stack.sh" start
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
    if [[ "$health" =~ \"loaded\"[[:space:]]*:[[:space:]]*true ]]; then
      if [[ -n "${API_KEY:-}${API_KEY_FILE:-}" ]]; then
        info "model loaded. Test the authenticated /v1/models endpoint with your key."
        return 0
      fi
      code="$(curl -s -m 5 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/v1/models" 2>/dev/null || true)"
      if [ "$code" = 200 ]; then
        info "SMOKE TEST PASSED: /health loaded=true, /v1/models 200"
        return 0
      fi
    fi
  done
  die "server not healthy after 180 s — inspect: $PREFIX/start-stack.sh logs   (or: docker logs $CONTAINER)"
}
smoke_test

# ---------------- 7. host tuning (optional) ----------------
info "=== 7/7 host tuning ==="
host_tuning() {
  if [ "$DO_HOST_TUNING" -ne 1 ]; then
    info "host tuning unchanged (optional via --install-host-tuning)"
    return 0
  fi
  info "applying host tuning (sudo; existing files backed up with .bak-kit)"
  [ "$DRY" -eq 1 ] && return 0
  local f b
  for f in "$HERE"/host-tuning/sysctl/*.conf; do
    b="/etc/sysctl.d/$(basename "$f")"
    if [ -f "$b" ]; then sudo cp -a "$b" "$b.bak-kit"; fi
    sudo cp "$f" "$b"
  done
  for f in "$HERE"/host-tuning/modprobe/*.conf; do
    b="/etc/modprobe.d/$(basename "$f")"
    if [ -f "$b" ]; then sudo cp -a "$b" "$b.bak-kit"; fi
    sudo cp "$f" "$b"
  done
  sudo sysctl --system >/dev/null
  info "host tuning applied (sysctls live; modprobe options apply at next module load/reboot)"
  info "note: 99-zram.conf assumes a zram swap device; on systems without it the swappiness value is harmless"
}
host_tuning

printf '\n'
info "=============================================="
if [ "$DRY" -eq 1 ]; then info " dry run only. No files installed."; else info " stack installed at: $PREFIX"; fi
info " API:                http://127.0.0.1:$PORT/v1 (OpenAI-compatible)"
info " web console:        http://127.0.0.1:$PORT/"
info " controls:           $PREFIX/start-stack.sh {start|stop|restart|status|logs}"
info " listen address:     ${HOST:-127.0.0.1} (loopback by default)"
info " remote access:      set an API key and restrict network access before sharing"
info " autostart:          container restart policy is 'no' (deliberate)."
info "                     docker update --restart unless-stopped $CONTAINER  (optional)"
info "=============================================="
