#!/usr/bin/env bash
# Tear down one VM's network plumbing.
set -euo pipefail

VM_NAME="${1:?VM name}"
if [[ $EUID -ne 0 ]]; then
  echo "needs root: sudo bash $0 $VM_NAME" >&2
  exit 1
fi

TAP="tap-h-$(echo -n "$VM_NAME" | sha1sum | cut -c1-9)"
TABLE="hermes_${VM_NAME//[^a-zA-Z0-9_]/_}"
NAT_TABLE="${TABLE}_nat"
JUMP_CHAIN="${TABLE}_fwd"

while h="$(nft -a list chain inet filter forward 2>/dev/null | awk -v c="jump $JUMP_CHAIN" '$0 ~ c {print $NF; exit}')"; [[ -n "$h" ]]; do
  nft delete rule inet filter forward handle "$h"
done
nft delete chain inet filter "$JUMP_CHAIN" 2>/dev/null || true
nft delete table inet "$TABLE" 2>/dev/null || true
nft delete table ip   "$NAT_TABLE" 2>/dev/null || true
ip link del "$TAP" 2>/dev/null || true

echo "ok: torn down (tap=$TAP, table=$TABLE)"
