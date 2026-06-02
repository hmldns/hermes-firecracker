#!/usr/bin/env bash
# Bring up TAP + NAT + forward rules for one Hermes VM.
# Parameterized by VM name. Idempotent. Coexists with host firewall in inet filter.
set -euo pipefail

VM_NAME="${1:?VM name (e.g. ctlst-inv)}"
HOST_CIDR="${2:?host cidr (e.g. 172.16.0.1/30)}"
WAN="${3:?wan iface}"

if [[ $EUID -ne 0 ]]; then
  echo "needs root: sudo bash $0 $VM_NAME $HOST_CIDR $WAN" >&2
  exit 1
fi

# Derived names (deterministic from VM_NAME)
TAP="tap-h-$(echo -n "$VM_NAME" | sha1sum | cut -c1-9)"   # ≤15 chars, unique per name
TABLE="hermes_${VM_NAME//[^a-zA-Z0-9_]/_}"                # safe nft identifier
NAT_TABLE="${TABLE}_nat"
JUMP_CHAIN="${TABLE}_fwd"

OWNER="${SUDO_USER:-$(logname 2>/dev/null || echo "$USER")}"

echo "==> vm=$VM_NAME tap=$TAP table=$TABLE owner=$OWNER"

# Tap
if ! ip link show "$TAP" >/dev/null 2>&1; then
  ip tuntap add "$TAP" mode tap user "$OWNER"
fi
ip addr replace "$HOST_CIDR" dev "$TAP"
ip link set "$TAP" up

sysctl -w net.ipv4.ip_forward=1 >/dev/null

# Our own tables
nft delete table inet "$TABLE" 2>/dev/null || true
nft delete table ip   "$NAT_TABLE" 2>/dev/null || true
nft -f - <<EOF
table inet $TABLE {
    chain forward {
        type filter hook forward priority 0; policy accept;
        ct state established,related accept
        iifname "$TAP" oifname "$WAN" accept
        oifname "$TAP" iifname "$WAN" accept
    }
}
table ip $NAT_TABLE {
    chain postrouting {
        type nat hook postrouting priority 100;
        iifname "$TAP" oifname "$WAN" masquerade
    }
}
EOF

# Inject jump into host firewall's inet filter forward (if it exists)
if nft list table inet filter >/dev/null 2>&1; then
  while h="$(nft -a list chain inet filter forward 2>/dev/null | awk -v c="jump $JUMP_CHAIN" '$0 ~ c {print $NF; exit}')"; [[ -n "$h" ]]; do
    nft delete rule inet filter forward handle "$h"
  done
  nft delete chain inet filter "$JUMP_CHAIN" 2>/dev/null || true
  nft -f - <<EOF
add chain inet filter $JUMP_CHAIN
add rule  inet filter $JUMP_CHAIN iifname "$TAP" oifname "$WAN" accept
add rule  inet filter $JUMP_CHAIN iifname "$WAN" oifname "$TAP" ct state established,related accept
insert rule inet filter forward jump $JUMP_CHAIN
EOF
fi

echo "ok: tap=$TAP cidr=$HOST_CIDR wan=$WAN"
echo "    table=inet $TABLE   nat=ip $NAT_TABLE   jump=inet filter/$JUMP_CHAIN"
