#!/usr/bin/env bash
set -euo pipefail

# Usage: ./scripts/run_rpmbuild_noninteractive.sh [SRPDIR] [IMAGE] [CONTAINER_NAME]
# Defaults:
#   SRPDIR=/home/builder/bootc-srpm-work
#   IMAGE=localhost/bootc-fedora-builder:ubi10

# Support optional flags: --keep-container (do not rm container after run)
# Allow overriding via environment: KEEP_CONTAINER=1 ./run_rpmbuild_noninteractive.sh ...
KEEP_CONTAINER=${KEEP_CONTAINER:-0}
COLLECT_DEBUG=${COLLECT_DEBUG:-0}
while [ "${1:-}" != "" ] && [[ "${1:-}" == --* ]]; do
  case "$1" in
    --keep-container)
      KEEP_CONTAINER=1
      shift
      ;;
    --help)
      echo "Usage: $0 [--keep-container] [SRPDIR] [IMAGE] [CONTAINER_NAME]";
      exit 0
      ;;
    --collect-debug)
      COLLECT_DEBUG=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2; exit 2
      ;;
  esac
done

SRPDIR=${1:-/home/builder/bootc-srpm-work}
IMAGE=${2:-localhost/bootc-fedora-builder:ubi10}
CONTAINER_NAME=${3:-bootc-rpmbuild-$(date +%s)}

echo "Running non-interactive rpmbuild"
echo "SRPDIR=$SRPDIR"
echo "IMAGE=$IMAGE"
echo "CONTAINER_NAME=$CONTAINER_NAME"

mkdir -p "$SRPDIR/rpmbuild"
chmod 0777 "$SRPDIR/rpmbuild" || true
: > "$SRPDIR/rpmbuild/build.log"
: > "$SRPDIR/rpmbuild/status" 2>/dev/null || true

echo "Starting container (detached)..."
echo "Container name: $CONTAINER_NAME"
  # NOTE: Use --entrypoint to override the image ENTRYPOINT and avoid double bash -lc issue
  # NOTE: Use :Z for SELinux relabeling so the container can access the mounted files
  podman run -d --name "$CONTAINER_NAME" --user 0 --entrypoint /bin/bash -v "$SRPDIR":/work:Z -w /work "$IMAGE" -lc $'
  set -x
  umask 000
  mkdir -p /work/rpmbuild
  touch /work/rpmbuild/build.log
  # Dump some debug info before running build
  echo "=== CONTAINER ENV ===" >> /work/rpmbuild/build.log 2>&1 || true
  env >> /work/rpmbuild/build.log 2>&1 || true
  echo "=== RPMS & RPMAUX ===" >> /work/rpmbuild/build.log 2>&1 || true
  which /usr/bin/rpmbuild >/dev/null 2>&1 && /usr/bin/rpmbuild --version >> /work/rpmbuild/build.log 2>&1 || true
  ls -la /work >> /work/rpmbuild/build.log 2>&1 || true
  if [ -f ./bootc-1.11.0-1.el10.src.rpm ]; then
    echo "=== SRPM CONTENTS ===" >> /work/rpmbuild/build.log 2>&1 || true
    rpm -qpl ./bootc-1.11.0-1.el10.src.rpm >> /work/rpmbuild/build.log 2>&1 || true
  else
    echo "SRPM not found in /work" >> /work/rpmbuild/build.log 2>&1 || true
  fi
  # Run rpmbuild and stream output to the host-mounted logfile, then write exit code
  ( /usr/bin/rpmbuild --rebuild --define "_topdir /work/rpmbuild" ./bootc-1.11.0-1.el10.src.rpm ) 2>&1 | tee -a /work/rpmbuild/build.log
  rc=${PIPESTATUS[0]:-0}
  echo "$rc" > /work/rpmbuild/status || true
  exit $rc
'

echo "Streaming logs (follow). Press Ctrl-C to stop streaming but leave build running."
tail -n +1 -F "$SRPDIR/rpmbuild/build.log" &
TAIL_PID=$!

echo "Waiting for container to finish..."
PODMAN_WAIT_OUTPUT=$(podman wait "$CONTAINER_NAME" 2>&1 || true)

# Ensure any final log output is flushed
sleep 0.5
kill "$TAIL_PID" 2>/dev/null || true

RC_FILE="$SRPDIR/rpmbuild/status"
if [ -s "$RC_FILE" ]; then
  RC="$(cat "$RC_FILE" 2>/dev/null || echo 1)"
elif [ -n "$PODMAN_WAIT_OUTPUT" ]; then
  RC="$(printf '%s' "$PODMAN_WAIT_OUTPUT" | tr -d '\n' | tr -d '\r' | sed -n '1p')"
else
  RC=1
fi
RC=${RC:-1}

echo
echo "Container wait output: $PODMAN_WAIT_OUTPUT"
echo "rpmbuild status (from $SRPDIR/rpmbuild/status): $RC"

echo "rpmbuild directory contents:"
ls -la "$SRPDIR/rpmbuild" || true

if [ "$COLLECT_DEBUG" -eq 1 ]; then
  DEBUG_DIR="$SRPDIR/rpmbuild/debug"
  mkdir -p "$DEBUG_DIR"
  echo "Collecting podman and journal debug info to $DEBUG_DIR"
  podman ps -a --no-trunc > "$DEBUG_DIR/podman-ps.txt" 2>&1 || true
  podman info --debug > "$DEBUG_DIR/podman-info.txt" 2>&1 || true
  podman logs "$CONTAINER_NAME" > "$DEBUG_DIR/podman-logs-$CONTAINER_NAME.txt" 2>&1 || true
  podman inspect "$CONTAINER_NAME" > "$DEBUG_DIR/inspect-$CONTAINER_NAME.json" 2>&1 || true
  journalctl -u podman --since "10 minutes ago" > "$DEBUG_DIR/journal-podman.txt" 2>&1 || true
  journalctl -t conmon --since "10 minutes ago" > "$DEBUG_DIR/journal-conmon.txt" 2>&1 || true
fi

if [ "$KEEP_CONTAINER" -eq 0 ]; then
  echo "Cleaning up container object (may be already removed)..."
  podman rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
else
  echo "Keeping container $CONTAINER_NAME for inspection (use podman logs/exec)."
fi

exit "$RC"
