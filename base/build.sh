#!/usr/bin/env bash
# Build the universal base rootfs.ext4.
# Outputs: $REPO/build/output/{rootfs.ext4, vmlinux, VERSION, MANIFEST.txt}
# Atomic: writes .new files then renames so running VMs keep their open inodes.
# No sudo: uses `mkfs.ext4 -d` to populate the ext4 directly.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$REPO/build/output"
TAG="hermes-firecracker-base:dev"
SIZE="${ROOTFS_SIZE:-3G}"
HERMES_VERSION="${HERMES_VERSION:-0.15.2}"

VMLINUX_URL="${VMLINUX_URL:-https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/v1.12/x86_64/vmlinux-6.1.128}"

mkdir -p "$OUT"
cd "$(dirname "$0")"

# 1. vmlinux (cached; idempotent)
if [[ ! -r "$OUT/vmlinux" ]]; then
  echo "==> downloading vmlinux from $VMLINUX_URL"
  curl -fL --progress-bar "$VMLINUX_URL" -o "$OUT/vmlinux.new"
  mv "$OUT/vmlinux.new" "$OUT/vmlinux"
fi
VMLINUX_SHA="$(sha256sum "$OUT/vmlinux" | cut -d' ' -f1)"
echo "ok: vmlinux sha256=${VMLINUX_SHA:0:16}..."

# 2. docker build (--network=host required when host kernel lacks veth module)
# sshd is baked in but NO authorized_keys: those are synthesized per-VM by
# `hermesctl init` from the host's ~/.ssh/*.pub and live in state.ext4.
echo "==> docker build $TAG (HERMES_VERSION=$HERMES_VERSION)"
BUILD_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

docker build --network=host \
  --build-arg "HERMES_VERSION=$HERMES_VERSION" \
  --build-arg "BUILD_TS=$BUILD_TS" \
  -t "$TAG" -f Dockerfile .

# 3. Export + populate ext4
TMP="$(mktemp -d -t hermes-base.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

echo "==> docker export → tar"
CID="$(docker create "$TAG")"
docker export "$CID" > "$TMP/rootfs.tar"
docker rm -f "$CID" >/dev/null

echo "==> extract tar to staging dir"
mkdir "$TMP/root"
tar -xf "$TMP/rootfs.tar" -C "$TMP/root"

echo "==> mkfs.ext4 -d -O ^has_journal (ro mount; no journal needed)"
truncate -s "$SIZE" "$OUT/rootfs.ext4.new"
mkfs.ext4 -q -F -O ^has_journal -d "$TMP/root" "$OUT/rootfs.ext4.new" >/dev/null

ROOTFS_SHA="$(sha256sum "$OUT/rootfs.ext4.new" | cut -d' ' -f1)"
VERSION="base-$(date +%Y.%m.%d)-${ROOTFS_SHA:0:8}"

# 4. Atomic rename
mv "$OUT/rootfs.ext4.new" "$OUT/rootfs.ext4"
chmod 0444 "$OUT/rootfs.ext4"

# 5. Manifest
cat > "$OUT/VERSION" <<EOF
$VERSION
EOF
cat > "$OUT/MANIFEST.txt" <<EOF
version: $VERSION
build_ts: $BUILD_TS
hermes_version: $HERMES_VERSION
vmlinux_url: $VMLINUX_URL
vmlinux_sha256: $VMLINUX_SHA
rootfs_sha256: $ROOTFS_SHA
rootfs_size_bytes: $(stat -c%s "$OUT/rootfs.ext4")
EOF

echo
echo "ok: $VERSION"
echo "    rootfs: $OUT/rootfs.ext4 ($(du -h "$OUT/rootfs.ext4" | cut -f1))"
echo "    vmlinux: $OUT/vmlinux"
echo "    manifest: $OUT/MANIFEST.txt"
