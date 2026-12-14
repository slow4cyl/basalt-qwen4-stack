#!/usr/bin/env bash
# get.sh — one-line bootstrap: fetch the kit, run its installer.
#
#   curl -fsSL https://raw.githubusercontent.com/slow4cyl/qwen4-rtx5090-stack/main/get.sh | bash
#
# Installer flags pass through after `--`:
#   curl -fsSL .../get.sh | bash -s -- --prefix DIR --no-start
set -euo pipefail
TARBALL="https://codeload.github.com/slow4cyl/qwen4-rtx5090-stack/tar.gz/refs/heads/main"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
printf 'get: fetching the kit (tarball of main)...\n'
curl -fsSL "$TARBALL" | tar xzf - -C "$TMP" --strip-components=1
[ -f "$TMP/install.sh" ] || { printf 'get: ERROR: install.sh missing from the tarball\n' >&2; exit 1; }
printf 'get: running install.sh %s\n' "$*"
bash "$TMP/install.sh" "$@"
