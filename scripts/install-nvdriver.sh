#!/usr/bin/env bash
# install-nvdriver.sh — optional host-level nvdriver install for basalt-qwen4-stack.
#
# Selected during setup: ./install.sh --driver nvdriver (or the interactive prompt).
# A Docker image can never contain a kernel driver — this installs nvdriver on
# the HOST; the engine image rides it through the NVIDIA container toolkit.
#
# Steps: detect kernel/arch/SecureBoot/GPU -> build from source (pinned sha)
#        -> install modules + depmod -> GSP firmware archive (sha256-verified)
#        -> write verified modprobe.d + modules-load.d config -> switch live
#        (or mark reboot pending when stock modules are in use).
#
# Flags:  --prefix DIR       build-dir parent (default ~/basalt-stack)
#         --build-dir DIR    source/build dir (default <prefix>/nvdriver-build)
#         --sha SHA          pin (default 6a82d2f0 = capella field-verified)
#         --master           track master tip instead of the pin
#         --fw-version V     firmware archive version (default 580.178.04)
#         --use-upstream     run the repo's own ./install.sh for distro config
#         --yes              non-interactive (auto-confirm package installs)
#         --dry-run          print the plan, change nothing
# Exit:   0 = nvdriver active | 2 = installed, reboot required | 3 = Secure Boot block
#
# Verified reference: capella — RTX 5090 (gb202), kernel 7.3.8-1-cachyos,
# nvdriver master 6a82d2f0, rustc 1.100.0 (rustup-pinned), LLVM=1 clang build,
# firmware 580.178.04, 6 modules in updates/nvdriver, 5 autoloaded.
set -euo pipefail

NVDRIVER_REPO="https://github.com/nvdriver/nvdriver"
FW_RELEASE_BASE="https://github.com/nvdriver/nvdriver-firmware/releases/download"
DEFAULT_SHA="6a82d2f0"
DEFAULT_FW_VERSION="580.178.04"
MODULES_LOAD="nvidia_rs nvidia_rs_modeset nvidia_rs_drm nvidia_rs_uvm_bridge nvidia_rs_modeset_bridge"
EXPECTED_KOS="nvidia_rs nvidia_rs_drm nvidia_rs_modeset nvidia_rs_peermem nvidia_rs_uvm_bridge nvidia_rs_modeset_bridge"
STOCK_MODULES="nvidia_uvm nvidia_drm nvidia_modeset nvidia"

PREFIX="$HOME/basalt-stack"
BUILD_DIR=""
SHA="$DEFAULT_SHA"
MASTER=0
FW_VERSION="$DEFAULT_FW_VERSION"
USE_UPSTREAM=0
DRY=0
YES=0

die()  { printf 'nvdriver-install: ERROR: %s\n' "$*" >&2; exit 1; }
info() { printf 'nvdriver-install: %s\n' "$*"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix)         PREFIX="${2:-}"; shift 2 ;;
    --build-dir)      BUILD_DIR="${2:-}"; shift 2 ;;
    --sha)            SHA="${2:-}"; shift 2 ;;
    --master)         MASTER=1; SHA=""; shift ;;
    --fw-version)     FW_VERSION="${2:-}"; shift 2 ;;
    --use-upstream)   USE_UPSTREAM=1; shift ;;
    --yes)            YES=1; shift ;;
    --dry-run)        DRY=1; shift ;;
    -h|--help)        sed -n '2,27p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                die "unknown option: $1 (see --help)" ;;
  esac
done

KVER="$(uname -r)"
ARCH="$(uname -m)"
case "$ARCH" in x86_64|aarch64) ;; *) die "unsupported arch: $ARCH" ;; esac
BUILD_DIR="${BUILD_DIR:-$PREFIX/nvdriver-build}"
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "not root and sudo not found"
  SUDO=sudo
fi

# ---------- detect + idempotency ----------
info "=== detect ==="
gpu_name="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1 || true)"
chip=""
case "$gpu_name" in
  *5090*) chip=gb202 ;;
  *5080*|*"5070 Ti"*) chip=gb203 ;;
  *5070*) chip=gb205 ;;
  *5060*) chip=gb206 ;;
  *5050*) chip=gb207 ;;
esac
info "kernel: $KVER   arch: $ARCH   GPU: ${gpu_name:-<none visible>}${chip:+   chip: $chip}"
loaded_mods="$(lsmod 2>/dev/null | awk '{print $1}' || true)"
if printf '%s\n' "$loaded_mods" | grep -qx nvidia_rs; then
  info "nvdriver is already the active kernel driver — nothing to do."
  exit 0
fi
sb="$(mokutil --sb-state 2>/dev/null || true)"
case "$sb" in
  *"SecureBoot enabled"*)
    info "Secure Boot is ENABLED."
    info "Unsigned nvdriver modules will not load, and the stock-driver blacklist"
    info "would leave the machine without a GPU driver after reboot."
    info "Sign + enroll the modules first (nvdriver docs/INSTALL.md, Secure Boot"
    info "section), or disable Secure Boot, then re-run. Refusing to touch the system."
    exit 3 ;;
  "")
    info "note: mokutil not found — cannot verify Secure Boot state; assuming off."
    info "      If Secure Boot IS on, the unsigned modules will not load." ;;
esac
stock_loaded=""
for m in $STOCK_MODULES; do
  if printf '%s\n' "$loaded_mods" | grep -qx "$m"; then stock_loaded="$stock_loaded $m"; fi
done
info "stock modules loaded:${stock_loaded:- none}"

# ---------- 1/6 prerequisites ----------
info "=== 1/6 prerequisites ==="
for c in git make python3 tar curl clang; do
  command -v "$c" >/dev/null 2>&1 || die "$c not found — the module build needs it (LLVM=1 kbuild requires clang); install it, then re-run"
done
hdr=""
for d in "/usr/lib/modules/$KVER/build" "/lib/modules/$KVER/build"; do
  if [ -e "$d" ]; then hdr="$d"; fi
done
if [ -z "$hdr" ]; then
  info "kernel headers/build tree for $KVER not found"
  os_id="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-}" || true)"
  pkg_cmd=""; pkg_note=""
  case "$os_id" in
    ubuntu|debian|linuxmint|pop) pkg_cmd="apt-get install -y linux-headers-$KVER"; pkg_note="sudo $pkg_cmd" ;;
    fedora|rhel|centos)          pkg_cmd="dnf install -y kernel-devel-$KVER";     pkg_note="sudo $pkg_cmd" ;;
    arch|cachyos|manjaro)        pkg_note="sudo pacman -S linux-headers  (variant may differ, e.g. linux-cachyos-headers — see nvdriver docs/INSTALL.md)" ;;
    *)                           pkg_note="install your distro's kernel headers/build package for $KVER (see nvdriver docs/INSTALL.md)" ;;
  esac
  if [ -n "$pkg_note" ]; then info "needed: $pkg_note"; fi
  if [ -n "$pkg_cmd" ] && [ "$YES" -eq 1 ] && [ "$DRY" -eq 0 ]; then
    info "installing headers..."
    $SUDO sh -c "$pkg_cmd" || die "package install failed — install headers manually, then re-run"
  else
    die "kernel headers for $KVER are required — install them, then re-run"
  fi
  for d in "/usr/lib/modules/$KVER/build" "/lib/modules/$KVER/build"; do
    if [ -e "$d" ]; then hdr="$d"; fi
  done
  [ -n "$hdr" ] || die "headers still not found after install attempt"
fi
info "kernel build tree: $hdr"
if ! command -v rustup >/dev/null 2>&1 && ! command -v cargo >/dev/null 2>&1; then
  info "rustup not found — the repo pins its toolchain via rust-toolchain (capella: rustup 1.29.3 / rustc 1.100.0)"
  if [ "$DRY" -eq 1 ]; then
    info "[dry-run] would install rustup (https://sh.rustup.rs)"
  else
    if [ "$YES" -ne 1 ]; then
      read -r -p "Install rustup now? [Y/n] " _a || _a=n
      case "$_a" in n|N) die "rustup required — install it, then re-run" ;; esac
    fi
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal || die "rustup install failed"
    if [ -f "$HOME/.cargo/env" ]; then . "$HOME/.cargo/env"; fi
    export PATH="$HOME/.cargo/bin:$PATH"
  fi
fi
if [ "$DRY" -eq 0 ]; then
  command -v rustup >/dev/null 2>&1 || command -v cargo >/dev/null 2>&1 || die "no rust toolchain found (rustup required)"
fi

# ---------- 2/6 source ----------
info "=== 2/6 source ==="
if [ -d "$BUILD_DIR/.git" ]; then
  info "reusing existing clone: $BUILD_DIR"
  if [ "$DRY" -eq 0 ]; then git -C "$BUILD_DIR" fetch --quiet origin 2>/dev/null || true; fi
else
  info "cloning $NVDRIVER_REPO -> $BUILD_DIR"
  if [ "$DRY" -eq 0 ]; then
    mkdir -p "$(dirname "$BUILD_DIR")"
    git clone --quiet "$NVDRIVER_REPO" "$BUILD_DIR" || die "clone failed"
  fi
fi
if [ "$MASTER" -eq 1 ]; then
  info "tracking master tip (--master)"
  if [ "$DRY" -eq 0 ]; then
    git -C "$BUILD_DIR" checkout --quiet master 2>/dev/null \
      || git -C "$BUILD_DIR" checkout --quiet -B master origin/master \
      || die "checkout master failed"
    git -C "$BUILD_DIR" pull --quiet --ff-only 2>/dev/null || true
  fi
else
  info "pinning $SHA (capella field-verified; --master tracks the tip instead)"
  if [ "$DRY" -eq 0 ]; then
    git -C "$BUILD_DIR" checkout --quiet "$SHA" || die "checkout $SHA failed"
  fi
fi

# ---------- 3/6 build ----------
info "=== 3/6 build (several minutes) ==="
if [ "$DRY" -eq 1 ]; then
  info "[dry-run] would run in $BUILD_DIR: make && make uvm-bridge && make modeset-bridge"
  info "[dry-run] would run: python3 tools/check_kernel_module.py + tools/check_modeset_symbol_conformance.py"
else
  make -C "$BUILD_DIR" || die "top-level make failed (see output: clang/headers/rustup?)"
  make -C "$BUILD_DIR" uvm-bridge || die "make uvm-bridge failed"
  make -C "$BUILD_DIR" modeset-bridge || die "make modeset-bridge failed"
  ( cd "$BUILD_DIR" && python3 tools/check_kernel_module.py ) || die "tools/check_kernel_module.py failed"
  ( cd "$BUILD_DIR" && python3 tools/check_modeset_symbol_conformance.py ) || info "warning: modeset symbol conformance check reported issues (continuing)"
fi

kos=""
missing=""
for m in $EXPECTED_KOS; do
  p="$(find "$BUILD_DIR" -name "$m.ko" 2>/dev/null | head -1 || true)"
  if [ -n "$p" ]; then kos="$kos $p"; else missing="$missing $m"; fi
done
if [ "$DRY" -eq 0 ]; then
  if [ -n "$missing" ]; then die "built modules missing:$missing — build incomplete?"; fi
  first_ko="$(printf '%s' "$kos" | awk '{print $1}')"
  vm="$(modinfo -F vermagic "$first_ko" 2>/dev/null || true)"
  case "$vm" in
    *"$KVER"*) : ;;
    *) die "vermagic mismatch: '$vm' vs kernel $KVER" ;;
  esac
  info "6 modules built, vermagic OK ($vm)"
fi

# ---------- 4/6 install modules + firmware ----------
info "=== 4/6 install modules + firmware ==="
dest="/lib/modules/$KVER/updates/nvdriver"
if [ "$DRY" -eq 1 ]; then
  info "[dry-run] would install the 6 .ko -> $dest/ and run depmod -a"
else
  $SUDO mkdir -p "$dest"
  # shellcheck disable=SC2086
  $SUDO cp $kos "$dest/"
  $SUDO depmod -a
  info "modules installed -> $dest/ (depmod done)"
fi
fw_target="/usr/lib/firmware/nvidia"
fw_skip=0
if [ -n "$chip" ] && ls "$fw_target/$chip/gsp/" >/dev/null 2>&1; then
  info "firmware for $chip already present — skipping download"
  fw_skip=1
fi
if [ "$fw_skip" -eq 0 ]; then
  url="$FW_RELEASE_BASE/linux-v$FW_VERSION/nvidia-linux-$ARCH-$FW_VERSION-firmware.tar.zst"
  info "firmware: $url (sha256-verified)"
  if [ "$DRY" -eq 1 ]; then
    info "[dry-run] would download + verify + extract the nvidia/ tree into /usr/lib/firmware/"
  else
    tmp="$(mktemp -d)"
    curl -fL --retry 3 -o "$tmp/fw.tar.zst" "$url" || {
      rm -rf "$tmp"
      die "firmware archive download failed — check the version exists (nvdriver-firmware releases; newest known: 620.85.02 — try --fw-version 620.85.02)"
    }
    curl -fL --retry 3 -o "$tmp/fw.sha256" "$url.sha256" || { rm -rf "$tmp"; die "firmware sha256 file download failed"; }
    want="$(awk '{print $1}' "$tmp/fw.sha256")"
    got="$(sha256sum "$tmp/fw.tar.zst" | awk '{print $1}')"
    if [ "$want" != "$got" ]; then rm -rf "$tmp"; die "firmware sha256 mismatch (want $want, got $got)"; fi
    info "firmware sha256 OK"
    tar --zstd -xf "$tmp/fw.tar.zst" -C "$tmp" 2>/dev/null \
      || tar -I zstd -xf "$tmp/fw.tar.zst" -C "$tmp" \
      || { rm -rf "$tmp"; die "cannot extract tar.zst — install zstd, then re-run"; }
    fw_root="$(find "$tmp" -type d -name nvidia | head -1 || true)"
    if [ -z "$fw_root" ]; then rm -rf "$tmp"; die "no nvidia/ firmware tree inside the archive"; fi
    $SUDO mkdir -p "$fw_target"
    $SUDO cp -a "$fw_root/." "$fw_target/"
    rm -rf "$tmp"
    info "firmware extracted -> $fw_target/"
  fi
fi

# ---------- 5/6 config ----------
info "=== 5/6 driver config ==="
if [ "$USE_UPSTREAM" -eq 1 ]; then
  info "--use-upstream: skipping the kit config write. Run the repo installer for distro-managed config:"
  info "  cd $BUILD_DIR && ./install.sh   (set CONFIGURE_MODPROBE=0 to opt out of its modprobe write)"
elif [ "$DRY" -eq 1 ]; then
  info "[dry-run] would write /etc/modprobe.d/nvdriver.conf (blacklist stock + char-major-195 alias + base options)"
  info "[dry-run] would write /etc/modules-load.d/nvdriver.conf ($MODULES_LOAD)"
else
  modconf="/etc/modprobe.d/nvdriver.conf"
  loadconf="/etc/modules-load.d/nvdriver.conf"
  tmpc="$(mktemp)"
  cat > "$tmpc" <<EOF
# Managed by basalt-qwen4-stack install-nvdriver.sh ($(date -u +%F))
# Base content verified on capella (2026-12-12). Machine-specific options
# (e.g. GPU OC offsets) are intentionally NOT included — add them yourself.
blacklist nouveau
blacklist nvidia
blacklist nvidia_drm
blacklist nvidia_modeset
blacklist nvidia_uvm
install nvidia /bin/false
install nvidia_drm /bin/false
install nvidia_modeset /bin/false
install nvidia_uvm /bin/false
alias char-major-195-* nvidia_rs
options nvidia_rs uvm_sysfs_compat=1 runtime_engines=1 pci_target=*
options nvidia_rs_drm modeset=1
EOF
  if [ -f "$modconf" ]; then $SUDO cp -a "$modconf" "$modconf.bak-kit"; fi
  $SUDO cp "$tmpc" "$modconf"
  rm -f "$tmpc"
  tmpm="$(mktemp)"
  printf '%s\n' $MODULES_LOAD > "$tmpm"
  if [ -f "$loadconf" ]; then $SUDO cp -a "$loadconf" "$loadconf.bak-kit"; fi
  $SUDO cp "$tmpm" "$loadconf"
  rm -f "$tmpm"
  info "config written (existing files backed up as .bak-kit)"
fi

# ---------- 6/6 activate ----------
info "=== 6/6 activate ==="
if [ "$DRY" -eq 1 ]; then
  info "[dry-run] would: unload stock modules (when idle) + modprobe the nvdriver stack + verify nvidia-smi"
  info "[dry-run] exit would be 0 (active) or 2 (reboot required)"
  exit 0
fi
if [ -n "$stock_loaded" ]; then
  apps="$(nvidia-smi --query-compute-apps=pid --format=csv,noheader 2>/dev/null || true)"
  if [ -n "$apps" ]; then
    info "GPU has compute processes attached:"
    printf '%s\n' "$apps" | sed 's/^/  pid /'
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx basalt-qwen4; then
      info "the stack container is running — stop it first, then re-run (or just reboot):"
      info "  $PREFIX/start-stack.sh stop   # or: docker stop basalt-qwen4"
    fi
    info "stock modules are in use — cannot switch live."
    info "A reboot completes the switch (modules + config are already installed)."
    exit 2
  fi
  info "unloading stock modules:$stock_loaded"
  for m in nvidia_uvm nvidia_drm nvidia_modeset nvidia; do
    if ! $SUDO rmmod "$m" 2>/dev/null; then
      info "could not unload $m — a reboot will complete the switch instead."
      exit 2
    fi
  done
fi
info "loading nvdriver modules..."
for m in $MODULES_LOAD; do
  if ! $SUDO modprobe "$m"; then
    info "modprobe $m failed — recent dmesg:"
    dmesg 2>/dev/null | tail -15 || true
    die "nvdriver module load failed (firmware present? vermagic? see dmesg above)"
  fi
done
sleep 2
if lsmod | awk '{print $1}' | grep -qx nvidia_rs; then
  if nvidia-smi --query-gpu=name --format=csv,noheader >/dev/null 2>&1; then
    info "nvdriver ACTIVE — nvidia-smi responds: $(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -1)"
  else
    info "nvdriver modules loaded but nvidia-smi not responding yet — check dmesg; stock NVIDIA userspace libs must be present"
  fi
else
  die "nvidia_rs not in lsmod after modprobe — see dmesg"
fi
printf '\n'
info "=================================================="
info " nvdriver active for kernel $KVER"
info " modules:  /lib/modules/$KVER/updates/nvdriver/"
info " firmware: /usr/lib/firmware/nvidia/"
info " config:   /etc/modprobe.d/nvdriver.conf + /etc/modules-load.d/nvdriver.conf"
info " NOTE: no DKMS — after a KERNEL UPDATE re-run this script BEFORE rebooting"
info "       (stock is blacklisted; a kernel without nvdriver modules = no GPU"
info "        driver at boot). Recovery: boot the previous kernel, or restore"
info "       the .bak-kit configs to bring stock back."
info "=================================================="
exit 0