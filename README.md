# hermes-firecracker

> **Work in progress.** v1 boots, SSHes in, runs Hermes. Plenty of rough edges. Not production. Not packaged.

A small set of scripts and a single-file Python CLI (`hermesctl`) for running the [Hermes Agent](https://github.com/NousResearch/hermes-agent) inside per-project [Firecracker](https://firecracker-microvm.github.io/) microVMs on a Linux host.

## What this solves

Hermes is an autonomous CLI agent — talks to LLMs, edits files, runs shell commands, sends messages on your behalf. To use it for anything real (Telegram bot integration, Google Workspace automation, code work on your own machine) it needs to be able to:

- edit files and run commands (it's an agent — that's the job)
- hold sensitive secrets in memory: Telegram bot token, LLM API keys, OAuth refresh tokens
- reach a small list of external APIs

You don't want any of that mixed with your host filesystem, your shell history, your other secrets, or your home network. A Docker container with capability drops covers ~80% of this. A Firecracker microVM with a per-VM kernel covers the rest, at the cost of more plumbing — KVM-level isolation, separate kernel space, no shared syscall surface with the host.

This repo is the Firecracker half. A Docker-runtime sibling is planned (same project manifest, weaker isolation, faster boot, host bind-mounted skills).

## What `hermesctl` does

A single Python script (uv-script shebang via PEP 723 inline deps — no `pip install`) that wraps the whole microVM lifecycle:

- **builds a universal base image** — Debian 12 slim + `uv` + Python 3.11 + Node 22 + `ffmpeg` + `ripgrep` + `hermes-agent` (pinned) + `sshd`, all baked into a single read-only `rootfs.ext4`. Mounted with `is_read_only=true` across N VMs — page cache shared, ~800MB ceiling regardless of how many VMs run.
- **per-project state image** (rw, persistent) — holds Hermes' sessions, SQLite, .env, OAuth tokens, `authorized_keys` synthesized from your host's `~/.ssh/*.pub` at init time.
- **per-project skills image** (ro) — built from the project's `agent-config/` directory. Rebuilds in ~150ms when you run `hermesctl refine`.
- **host networking** — TAP + nftables tables + masquerade NAT + a jump chain injected into the host firewall so guest egress survives `policy drop`. Parameterized by VM name, idempotent, runs under `sudo`.
- **tmux orchestration** — single shared session `hermes`, one window per running VM (window name = VM name), single pane, auto-closes when firecracker exits. `hermesctl attach <vm>` selects the right window.
- **SSH on demand** — `hermesctl ssh <vm>` opens an interactive shell inside the guest. sshd is baked into the base but only starts if the VM was booted with `--ssh`. Key-only auth. Per-VM `known_hosts` so it doesn't pollute `~/.ssh/known_hosts`.
- **introspection** — `hermesctl info <vm>` prints a single-screen view: every mount, every path, image versions, network state, SSH state, kernel cmdline.

You point at a project repo containing a `hermes-vm.toml` manifest, run `hermesctl init`, then `up`/`ssh`/`refine`/`down` to drive the VM.

## Quickstart

### Host requirements

- Linux with KVM (`/dev/kvm` readable+writable for your user)
- `firecracker` 1.15+ (Arch: `pacman -S firecracker`)
- `docker` (user in `docker` group — used only at base-build time)
- `nft`, `tmux`, `curl`, `jq`, `e2fsprogs` ≥ 1.43 (for `mkfs.ext4 -d`)
- `uv` for the CLI's PEP 723 script (it bootstraps its own venv on first run)
- `~/.local/bin` on PATH

Arch note: if your running kernel doesn't match the installed `linux-lts` package (common after upgrade-without-reboot), tun/veth modules will be missing. See `restore-running-kernel-modules.sh` for the pacman-cache extraction workaround. Or just reboot.

### Install

```bash
git clone <this repo> ~/devel/hermes-firecracker
cd ~/devel/hermes-firecracker
./install.sh                    # symlinks hermesctl to ~/.local/bin/
hermesctl doctor                # verify host
hermesctl base build            # docker build → ext4 + vmlinux fetch; ~5-10 min first run
```

### Per-project setup

Inside any project repo (e.g. `~/devel/myproject/`), drop a manifest:

```toml
# hermes-vm.toml
name = "myproject"
vcpus = 2
mem_mib = 1024
agent_config_path = "agent-config/"   # Hermes' SOUL.md, skills/, MEMORY.md live here
env_path = ".env"                     # secrets for the guest (mode 600)
```

Then:

```bash
cd ~/devel/myproject
hermesctl init                              # creates state.ext4, skills.ext4, synthesizes authorized_keys
hermesctl up myproject --mode shell --ssh   # boots in tmux, starts sshd
hermesctl ssh myproject                     # interactive shell inside guest
hermesctl info myproject                    # show everything
hermesctl down myproject                    # clean shutdown + teardown
```

In prod mode (`hermesctl up myproject`, no `--mode shell`) the guest execs Hermes directly instead of dropping into bash.

## What gets created

**Host artifacts** (shared across all VMs):

```
~/devel/hermes-firecracker/build/output/
  rootfs.ext4          # ~1.2GB universal base, mode 0444
  vmlinux              # Firecracker CI 6.1.128
  VERSION              # base-YYYY.MM.DD-<sha256[:8]>
  MANIFEST.txt         # hermes_version, vmlinux_sha, rootfs_sha, build_ts
```

**Per-VM state** (named after the VM, persistent across reboots):

```
~/.local/state/hermes-firecracker/<vm-name>/
  state.ext4           # 1GB rw — .env, authorized_keys, Hermes state, SQLite
  skills.ext4          # 128MB ro — built from <repo>/agent-config/
  vmconfig.json        # regenerated each `up`
  console.log          # firecracker stdout/stderr (tee'd from tmux)
  api.sock             # Firecracker API
  vsock.sock           # virtio-vsock, CID 3 (reserved for future exec channel)
  project              # absolute path back to the project repo
```

**Inside the guest**:

```
/                                  # ro base — Hermes binary + deps
/opt/hermes-config/                # ro, from <repo>/agent-config/
/var/lib/hermes/state/             # rw, persistent
/run/hermes/.env                   # tmpfs, sourced at boot
```

## tmux convention

```
session 'hermes'                       (constant — same for all VMs)
├── window 'myproject'                 (one per running VM)
└── window 'otherproject'              (etc.)
```

Single pane per window, no splits. Window auto-closes when firecracker exits.

```bash
hermesctl attach myproject       # tmux attach + select-window
hermesctl logs -f myproject      # tail console.log (works detached)
```

## Threat model

The point is filesystem and secret isolation against an agent that *might* go off the rails — not against an actively malicious adversary running arbitrary code.

Layered defenses:

- **per-VM kernel** (Firecracker on KVM) — a compromised agent can't reach the host kernel
- **ro rootfs** — base layer survives any in-guest write attempt; persistent damage limited to per-VM state
- **separate state mount** — Hermes' writes and secrets live on a per-VM ext4, never on the base
- **host-side egress filtering** — TAP iface + nftables masquerade + jump chain injected into the host firewall (per-FQDN allowlist tightening is a TODO — currently full NAT in debug mode)
- **key-only SSH** — no passwords; authorized_keys synthesized per-VM from your host's `~/.ssh/*.pub`
- **no virtio-fs, no 9p, no shared memory** — there is no live filesystem path from host to guest by design

This is **not** a substitute for sandboxing genuinely untrusted code. It's hardening for an agent you wrote (or chose to run) and want to keep from accidentally torching your home directory.

## Architecture

```
host                                                guest
──────────────────────────────────                 ──────────────────────────────────
~/devel/hermes-firecracker/                         /                  (ro)
  base/Dockerfile                                   /opt/hermes-config/(ro from /dev/vdb)
  base/build.sh                                     /var/lib/hermes/state/ (rw, /dev/vdc)
  base/rootfs/sbin/hermes-init                      /run/hermes/.env   (tmpfs)
  net/up.sh net/down.sh                             sshd               (key auth, opt-in)
  hermesctl                                         hermes             (PID-1 sourced)

~/.local/state/hermes-firecracker/<vm>/             eth0 172.16.0.2/30
  state.ext4 skills.ext4 vmconfig.json              ↕ virtio-net
  console.log api.sock vsock.sock                   ↕
                                                    tap-h-<sha9(vm)> 172.16.0.1/30
                                                    ↕ host nftables (masquerade + jump)
                                                    ↕
                                                    $WAN → internet (allowlist TODO)
```

## CLI reference

```
hermesctl doctor                       # verify host requirements
hermesctl base build                   # build the universal rootfs.ext4
hermesctl base info                    # show current base manifest
hermesctl init [-n <name>]             # register a VM (reads hermes-vm.toml from cwd up)
hermesctl up <vm> [--mode prod|shell] [--ssh]   # boot in tmux
hermesctl down <vm>                    # SIGTERM firecracker + tear down host net
hermesctl restart <vm> [...]           # down + up; passes through --mode and --ssh
hermesctl refine <vm>                  # rebuild skills.ext4 from repo + restart
hermesctl shell <vm>                   # restart in debug-shell mode (bash instead of hermes)
hermesctl attach <vm>                  # tmux attach + select-window
hermesctl ssh <vm> [-- <ssh args>]     # ssh root@guest (requires VM booted with --ssh)
hermesctl exec <vm> -- <cmd>           # (planned, vsock-based — not yet implemented)
hermesctl logs [-f] <vm>               # cat or tail console.log
hermesctl ls                           # all registered VMs + running status
hermesctl info <vm>                    # everything about a VM in one table
hermesctl keys-refresh <vm>            # re-synthesize authorized_keys from host
```

## Future work

- **FUSE-based live skills mount** — Firecracker doesn't ship virtio-fs in mainline. A user-space FUSE filesystem running in the guest, backed by vsock-tunneled file ops to the host's `agent-config/`, would let you edit on the host and see changes live in the guest — replacing the rebuild-and-restart `refine` cycle. This is probably the right answer for the live-edit UX many users will want.
- **Egress allowlist tightening** — replace "forward accept" with per-FQDN IP-sets refreshed by a host-side timer (`api.anthropic.com`, `api.telegram.org`, `*.googleapis.com`, etc.).
- **Snapshot/restore** — Firecracker supports it natively; would cut warm-restart from ~3s to sub-second once `acpid`-based clean shutdown is verified.
- **Docker runtime sibling** — same `hermes-vm.toml` schema, host bind-mounted skills (no rebuild), `docker exec` for terminal-in, no sudo for daily ops. Planned as a parallel backend (`hermesctl --backend docker`).
- **vsock exec listener** — the vsock device is already in `vmconfig.json`; a small guest-side listener would let `hermesctl exec` drop in without sshd.
- **In-guest overlayfs + pivot_root** — current ro rootfs causes `/etc/resolv.conf` and `/root/.bashrc` write warnings (non-fatal). Proper overlayfs with tmpfs upper would make the rootfs transparently writable for ephemera.
- **Multi-VM concurrency** — v1 hardcodes the `172.16.0.0/30` subnet and CID 3 for the single VM use case. Multi-VM needs an allocator for TAP CIDR + vsock CID.

## License

TBD.
