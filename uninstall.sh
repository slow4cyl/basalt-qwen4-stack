#!/usr/bin/env bash
# uninstall.sh — remove the Basalt serving stack (container, image, prefix).
# Host tuning (if installed) is NOT removed automatically; revert commands are printed.
set -uo pipefail

VARIANT=stable
FORCE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --variant) [ "$#" -gt 1 ] || exit 2; VARIANT="$2"; shift 2 ;;
    --force) FORCE=1; shift ;;
    -h|--help) echo "Usage: [PREFIX=DIR] [CONTAINER=NAME] ./uninstall.sh [--variant stable|p24] [--force]"; exit 0 ;;
    *) echo "Unknown option $1" >&2; exit 2 ;;
  esac
done
case "$VARIANT" in
  stable)
    PREFIX="${PREFIX:-$HOME/basalt-stack}"
    IMAGE_TAG="basalt-qwen4:perf-p2b4"
    CONTAINER="${CONTAINER:-basalt-qwen4}" ;;
  p24)
    PREFIX="${PREFIX:-$HOME/basalt-stack-p24}"
    IMAGE_TAG="basalt-qwen4:p24-0.8.0"
    CONTAINER="${CONTAINER:-basalt-qwen4-p24}" ;;
  *) echo "Expected stable or p24" >&2; exit 2 ;;
esac
if [ -f "$PREFIX/.stack-variant" ]; then
  if [[ "$(<"$PREFIX/.stack-variant")" != "$VARIANT" ]]; then
    echo "Installation and --variant disagree. Nothing removed." >&2
    exit 1
  fi
elif [ "$VARIANT" = p24 ] || [ ! -f "$PREFIX/start-stack.sh" ] || [ ! -f "$PREFIX/qwen4.sh" ]; then
  echo "No matching installation at $PREFIX. Nothing removed." >&2
  exit 1
fi
if [[ "$(realpath "$PREFIX")" == / || "$(realpath "$PREFIX")" == "$(realpath "$HOME")" ]]; then
  echo "Refusing to remove the root or home directory." >&2
  exit 1
fi

if [ "$FORCE" -ne 1 ]; then
  printf 'This removes:\n  container %s\n  image %s\n  %s (INCLUDING the 34 GB model pack)\n' "$CONTAINER" "$IMAGE_TAG" "$PREFIX"
  read -r -p 'Proceed? [y/N] ' ans
  case "$ans" in
    y|Y) : ;;
    *) echo 'aborted'; exit 0 ;;
  esac
fi

docker rm -f "$CONTAINER" >/dev/null 2>&1 && echo "removed container $CONTAINER" || echo "container $CONTAINER not present"
docker rmi "$IMAGE_TAG" >/dev/null 2>&1 && echo "removed image $IMAGE_TAG" || echo "image $IMAGE_TAG not present (left untouched)"
if [ -d "$PREFIX" ]; then
  rm -rf -- "$PREFIX" && echo "removed $PREFIX"
else
  echo "prefix $PREFIX not present"
fi

echo
echo 'Host tuning revert (if you applied it with --install-host-tuning):'
echo '  Check the original files in /etc/sysctl.d and /etc/modprobe.d.'
echo '  Restore your .bak-kit files before removing settings. Then run sudo sysctl --system.'
echo 'done.'
