#!/usr/bin/env bash
# uninstall.sh — remove the Basalt serving stack (container, image, prefix).
# Host tuning (if installed) is NOT removed automatically; revert commands are printed.
set -uo pipefail

PREFIX="${PREFIX:-$HOME/basalt-stack}"
IMAGE_TAG="basalt-qwen4:main-cvec-separate"
CONTAINER="basalt-qwen4"

FORCE=0
[ "${1:-}" = "--force" ] && FORCE=1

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
  rm -rf "$PREFIX" && echo "removed $PREFIX"
else
  echo "prefix $PREFIX not present"
fi

echo
echo 'Host tuning revert (if you applied it with --install-host-tuning):'
echo '  sudo rm -f /etc/sysctl.d/99-inference-host.conf* /etc/sysctl.d/99-latency-tuning.conf* /etc/sysctl.d/99-zram.conf.bak-kit /etc/modprobe.d/99-nvme-poll.conf.bak-kit'
echo '  # then restore your own versions from the .bak-kit files and run: sudo sysctl --system'
echo 'done.'