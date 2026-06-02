#!/usr/bin/env bash
# Install hermesctl into ~/.local/bin/ as a symlink to the repo copy.
# Re-run after `git pull` to pick up CLI changes (the symlink stays valid).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HOME/.local/bin"

mkdir -p "$BIN"
ln -sf "$HERE/hermesctl" "$BIN/hermesctl"

# State and build dirs (created lazily by hermesctl, but seed for clarity)
mkdir -p "$HOME/.local/state/hermes-firecracker"
mkdir -p "$HERE/build/output"

echo "ok: linked $BIN/hermesctl -> $HERE/hermesctl"

if ! printf '%s\n' "$PATH" | tr ':' '\n' | grep -qx "$BIN"; then
  echo
  echo "warning: $BIN is NOT in your PATH"
  echo "add to ~/.bashrc or ~/.zshrc:    export PATH=\"\$HOME/.local/bin:\$PATH\""
fi

echo
echo "next:"
echo "  hermesctl doctor          # confirm host is ready"
echo "  hermesctl base build      # build the universal base image"
echo "  cd <project-repo> && hermesctl init     # register a VM"
echo "  hermesctl up <name>       # boot it in tmux"
