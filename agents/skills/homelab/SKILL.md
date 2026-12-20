---
name: homelab
description: Facts about my machines and how to reach them. Use when a task involves another machine, ssh, deploying or rebuilding NixOS, choosing where to run something, Wake-on-LAN, or finding a secret.
---

# My machines

All hosts run NixOS from the flake in `~/.dotfiles`. Run `hostname` to see
which one you are on.

| Host | SSH target | What it is for |
| --- | --- | --- |
| `workstation` | `workstation.tail37a5eb.ts.net` | Main machine for agents and heavy work (NVIDIA GPU). Runs the T3 Code server; I usually drive it from the Galaxy laptop. A desktop whose monitors are mostly off; will become fully headless. May be asleep, see below. |
| `galaxy-book6-pro` | `galaxy-book6-pro.tail37a5eb.ts.net` | My daily laptop. Client for the workstation, not a place to run long jobs. |
| `hp-server` | `hp-server-1.tail37a5eb.ts.net` | Headless, always on, 8 GiB RAM. Services only: Keycloak, OpenCloud, Obsidian LiveSync (CouchDB), Radicale, Syncthing, backups, monitoring hub (Grafana). Never run agents or builds here. |
| `lenovo-yoga-pro-7` | `lenovo-yoga-pro-7.tail37a5eb.ts.net` | Spare laptop, mostly unused. May become a headless server. |

## SSH

- Use the full Tailscale name from the table: `ssh <name> '<command>'`. It
  works at home and away, without prompts.
- Don't use the short aliases (`workstation`, `server`, `*-tailscale`). They
  open my tmux session and fail when you pass a command.
- The SSH config is `modules/features/network/ssh-config.nix`.

## Waking the workstation

If the workstation doesn't answer, it may be asleep. Run `wake-workstation`
on galaxy-book6-pro or hp-server (`modules/features/network/wake-on-lan.nix`).
On the laptop it relays through hp-server, so it works away from home too.

## Details and changes

- A host's real configuration is `~/.dotfiles/hosts/<host>/configuration.nix`
  and the modules it imports. Read it instead of guessing what runs where.
- Ports: `~/.dotfiles/docs/PORTS.md`.
- Ask before you rebuild or switch any host (`nixos-rebuild`) or restart a
  service on another machine.

## Secrets

Secrets are encrypted with sops in `~/.dotfiles/secrets/` and decrypted at
boot to `/run/secrets/<name>`. See `docs/SECRETS.md`. Never print, copy or
commit a secret's value. Refer to it by its file and key.
