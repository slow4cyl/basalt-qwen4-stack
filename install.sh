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
#   ./install.sh --driver stock|nvdriver  host driver choice (interactive prompt if omitted)
#   ./install.sh --yes                    non-interactive defaults (stock driver)
#   ./install.sh --dry-run                print the plan, change nothing
#
# Downloads (public, permissive — see README "Licenses"):
#   model pack   34.4 GB   Hugging Face jesdga/Qwen4-35B-A3B-Basalt (Apache-2.0)
#   engine       ~100 MB   github.com/jesdga95/basalt @ e98ded51 (MIT)
#   cvec vectors  428 KB   github.com/cxfcxf/qwen4-35b-cvec (Apache-2.0)
#   GSP firmware (only with --driver nvdriver): nvdriver-firmware release archive
# Requires: Linux x86_64, Docker + NVIDIA container toolkit, an sm_120/121
# Blackwell GPU, >= 50 GB free disk, curl or wget, git + python3 (build mode).
set -euo pipefail

PREFIX="$HOME/basalt-stack"
MODE=build
IMAGE_TAR=""
PORT=18185
DO_HOST_TUNING=0
SKIP_VERIFY=0
DRY=0
DO_START=1
DRIVER=""
YES=0

ENGINE_REPO="https://github.com/jesdga95/basalt.git"
ENGINE_SHA="e98ded51ac173551e9512fbaabc67fb7473f9b80"
IMAGE_TAG="basalt-qwen4:main-cvec-separate"
CUDA_TAG="13.4.3"
CONTAINER="basalt-qwen4"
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
    --mode)                MODE="${2:-}"; shift 2 ;;
    --image-tar)           IMAGE_TAR="${2:-}"; shift 2 ;;
    --prefix)              PREFIX="${2:-}"; shift 2 ;;
    --port)                PORT="${2:-}"; shift 2 ;;
    --no-start)            DO_START=0; shift ;;
    --install-host-tuning) DO_HOST_TUNING=1; shift ;;
    --skip-verify)         SKIP_VERIFY=1; shift ;;
    --driver)              DRIVER="${2:-}"; shift 2 ;;
    --yes)                 YES=1; shift ;;
    --dry-run)             DRY=1; shift ;;
    -h|--help)             sed -n '2,23p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                     die "unknown option: $1 (see --help)" ;;
  esac
done
{ [ "$MODE" = build ] || [ "$MODE" = load ]; } || die "--mode must be build|load"
if [ -n "$DRIVER" ]; then
  case "$DRIVER" in stock|nvdriver) ;; *) die "--driver must be stock|nvdriver" ;; esac
fi
if [ "$MODE" = load ] && [ -z "$IMAGE_TAR" ]; then die "--mode load needs --image-tar PATH"; fi

# ---------------- 1. preflight ----------------
info "=== 1/9 preflight ==="
[ "$(uname -s)" = Linux ] || die "Linux only (got $(uname -s))"
[ "$(uname -m)" = x86_64 ] || info "warning: x86_64 expected (got $(uname -m)) — the pinned image/build path assumes it"
command -v docker >/dev/null 2>&1 || die "docker not found — install Docker + the NVIDIA container toolkit first (README: Prerequisites)"
command -v git >/dev/null 2>&1 || [ "$MODE" = load ] || die "git not found (needed for --mode build)"
command -v python3 >/dev/null 2>&1 || [ "$MODE" = load ] || die "python3 not found (the cvec patch step needs it in build mode)"
if [ "$DRY" -eq 0 ]; then
  docker info >/dev/null 2>&1 || die "docker daemon not reachable (permissions? add your user to the docker group)"
  command -v nvidia-smi >/dev/null 2>&1 || die "nvidia-smi not found — install the NVIDIA driver userspace first (stock 580+ package; the nvdriver option also needs its libcuda userspace — README: Driver architecture)"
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
info "plan: pack + cvec vectors -> $PREFIX/models, wrapper+profile-> $PREFIX, engine image $IMAGE_TAG ($MODE, cvec-separate patch), port $PORT"

# ---------------- 2. host driver choice ----------------
info "=== 2/9 host driver choice ==="
if [ -z "$DRIVER" ]; then
  if [ "$YES" -eq 1 ] || [ ! -t 0 ]; then
    DRIVER=stock
    info "no --driver given (and no TTY / --yes): defaulting to stock."
  else
    printf 'Host driver for this stack (the Docker image is driver-agnostic either way):\n'
    printf '  1) stock    - NVIDIA driver 580+ already installed (zero extra steps) [default]\n'
    printf '  2) nvdriver - clean-room Rust driver, built for your kernel now\n'
    printf '               (sudo; ~10-20 min; GSP firmware download; reboot may be required)\n'
    read -r -p 'Choice [1/2]: ' _dchoice || _dchoice=1
    case "${_dchoice:-1}" in 2) DRIVER=nvdriver ;; *) DRIVER=stock ;; esac
  fi
fi
info "driver choice: $DRIVER"

# ---------------- 3. layout + configs ----------------
info "=== 3/9 layout + config ==="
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

# ---------------- 4. model pack ----------------
info "=== 4/9 model pack (34.4 GB) ==="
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

# ---------------- 4b. cvec pair vectors + generated launcher ----------------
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
  if [ -f "$dest" ]; then
    got="$(sha256_of "$dest")"
    if [ "$got" = "$want" ]; then info "cvec vector $f already present (sha256 OK)"; return 0; fi
    info "cvec vector $f present but sha256 mismatch — re-downloading"
    rm -f "$dest"
  fi
  if [ "$DRY" -eq 1 ]; then info "[dry-run] would download cvec vector $f"; return 0; fi
  info "downloading cvec vector: $f"
  if command -v curl >/dev/null 2>&1; then
    curl -sfL --retry 3 -o "$dest.part" "$CVEC_VEC_BASE/$f" && mv "$dest.part" "$dest" || { rm -f "$dest.part"; return 1; }
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$dest.part" "$CVEC_VEC_BASE/$f" && mv "$dest.part" "$dest" || { rm -f "$dest.part"; return 1; }
  else
    die "need curl or wget to download the cvec vectors"
  fi
  got="$(sha256_of "$dest")"
  if [ "$got" != "$want" ]; then info "cvec vector $f sha256 mismatch after download"; return 1; fi
  info "cvec vector $f sha256 OK"
}
generate_launcher() {
  # start-stack.sh: qwen4.sh with the kit's paths/ports baked in. The cvec dose
  # is the wrapper default; bake EXTRA_ARGS="" explicitly when the vector files
  # are unavailable so the recipient starts stock instead of failing at start.
  info "generating start-stack.sh launcher"
  [ "$DRY" -eq 1 ] && return 0
  if [ "$CVEC_OK" -eq 1 ]; then
    cat > "$PREFIX/start-stack.sh" <<EOF
#!/usr/bin/env bash
# kit-generated launcher: qwen4.sh with the kit's paths/ports baked in.
exec env MODEL_DIR="$PREFIX/models" CACHE_DIR="$PREFIX/cache" IMAGE="$IMAGE_TAG" PORT="$PORT" \\
  "$PREFIX/qwen4.sh" "\$@"
EOF
  else
    cat > "$PREFIX/start-stack.sh" <<EOF
#!/usr/bin/env bash
# kit-generated launcher: qwen4.sh with the kit's paths/ports baked in.
# cvec pair vectors were unavailable at install time -> stock start (no dose).
exec env MODEL_DIR="$PREFIX/models" CACHE_DIR="$PREFIX/cache" IMAGE="$IMAGE_TAG" PORT="$PORT" EXTRA_ARGS="" \\
  "$PREFIX/qwen4.sh" "\$@"
EOF
  fi
  chmod +x "$PREFIX/start-stack.sh"
}
if cvec_fetch "$CVEC_VEC1" "$CVEC_VEC1_SHA256" && cvec_fetch "$CVEC_VEC2" "$CVEC_VEC2_SHA256"; then
  CVEC_OK=1
else
  info "WARNING: cvec pair vectors unavailable — start-stack.sh will start STOCK (no dose)."
  info "  Fetch manually into $PREFIX/models/ and restart with the dose:"
  info "  curl -L -o $PREFIX/models/$CVEC_VEC1 $CVEC_VEC_BASE/$CVEC_VEC1"
  info "  curl -L -o $PREFIX/models/$CVEC_VEC2 $CVEC_VEC_BASE/$CVEC_VEC2"
fi
generate_launcher

# ---------------- 5. engine image ----------------
info "=== 5/9 engine image ($MODE mode) ==="
if [ "$MODE" = build ]; then
  build_image() {
    info "building $IMAGE_TAG from $ENGINE_REPO @ ${ENGINE_SHA:0:8} + cvec-separate patch (CUDA_TAG=$CUDA_TAG)"
    [ "$DRY" -eq 1 ] && return 0
    if [ ! -d "$PREFIX/src/.git" ]; then
      git clone --quiet "$ENGINE_REPO" "$PREFIX/src"
    fi
    git -C "$PREFIX/src" checkout --quiet "$ENGINE_SHA"
    # cvec-separate patch: rank-2 control-vector combine (--cvec-combine separate),
    # required by the standing dose. Anchor-guarded apply script (fails loudly on
    # a drifted tree) + flag-table regeneration via the tree's own tools/flags/gen.py.
    if grep -q "int cvec_combine" "$PREFIX/src/include/basalt/models/qwen4exp/options.hpp" 2>/dev/null; then
      info "cvec-separate patch already applied — skipping"
    else
      info "applying cvec-separate patch"
      ( cd "$PREFIX/src" && python3 "$HERE/$CVEC_PATCH/apply-cvec-separate.py" )
    fi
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

# ---------------- 6. host driver install (nvdriver) ----------------
info "=== 6/9 host driver ($DRIVER) ==="
REBOOT_NEEDED=0
install_driver() {
  if [ "$DRIVER" != nvdriver ]; then
    info "stock path: nothing to install (prereq: NVIDIA 580+ userspace present)."
    return 0
  fi
  if [ "$DRY" -eq 1 ]; then
    info "[dry-run] would run scripts/install-nvdriver.sh --prefix $PREFIX (build + firmware + config + switch)"
    return 0
  fi
  local rc=0
  if [ "$YES" -eq 1 ]; then
    bash "$HERE/scripts/install-nvdriver.sh" --prefix "$PREFIX" --yes || rc=$?
  else
    bash "$HERE/scripts/install-nvdriver.sh" --prefix "$PREFIX" || rc=$?
  fi
  case "$rc" in
    0) info "nvdriver active on the host." ;;
    2) REBOOT_NEEDED=1; info "nvdriver installed; REBOOT required to complete the switch." ;;
    3) die "Secure Boot is enabled — sign+enroll nvdriver modules first (guidance printed above); not continuing the switch." ;;
    *) die "install-nvdriver.sh failed (rc=$rc)" ;;
  esac
}
install_driver

# ---------------- 7. start ----------------
info "=== 7/9 start ==="
start_server() {
  if [ "$REBOOT_NEEDED" -eq 1 ]; then
    info "reboot pending — start the stack AFTER rebooting with:"
    info "  $PREFIX/start-stack.sh start"
    return 0
  fi
  if [ "$DO_START" -ne 1 ]; then info "--no-start: skipping launch (start later: $PREFIX/start-stack.sh start)"; return 0; fi
  info "starting server: MODEL_DIR=$PREFIX/models CACHE_DIR=$PREFIX/cache PORT=$PORT"
  [ "$DRY" -eq 1 ] && return 0
  MODEL_DIR="$PREFIX/models" CACHE_DIR="$PREFIX/cache" IMAGE="$IMAGE_TAG" PORT="$PORT" "$PREFIX/qwen4.sh" start
}
start_server

# ---------------- 8. smoke test ----------------
info "=== 8/9 smoke test ==="
smoke_test() {
  if [ "$REBOOT_NEEDED" -eq 1 ]; then info "skipped (reboot pending)"; return 0; fi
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
  die "server not healthy after 180 s — inspect: $PREFIX/start-stack.sh logs   (or: docker logs $CONTAINER)"
}
smoke_test

# ---------------- 9. host tuning (optional) ----------------
info "=== 9/9 host tuning ==="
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
info " stack installed at: $PREFIX"
info " API:                http://127.0.0.1:$PORT/v1 (OpenAI-compatible)"
info " web console:        http://127.0.0.1:$PORT/"
info " controls:           $PREFIX/start-stack.sh {start|stop|restart|status|logs}"
if [ "$DRIVER" = nvdriver ]; then
  info " driver:             nvdriver (clean-room Rust, host kernel modules)"
else
  info " driver:             stock NVIDIA (host userspace + kernel module)"
fi
if [ "$REBOOT_NEEDED" -eq 1 ]; then
  info " NOTE: reboot required before the first start (driver switch pending)."
fi
info " security note:      the API binds 0.0.0.0 with NO key by default —"
info "                     set API_KEY_FILE (or API_KEY) before exposing it,"
info "                     or restrict the port with your firewall."
info " autostart:          container restart policy is 'no' (deliberate)."
info "                     docker update --restart unless-stopped $CONTAINER  (optional)"
info "=============================================="