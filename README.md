<p align="center"><picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/swizzin-logo-light.png">
  <img src=".github/assets/swizzin-logo.png" alt="swizzin" width="220">
</picture></p>

<h1 align="center">swizzin · sheergood fork</h1>

<p align="center">
  <a href="https://github.com/sheergood/swizzin/actions/workflows/fork-ci.yml"><img src="https://github.com/sheergood/swizzin/actions/workflows/fork-ci.yml/badge.svg?branch=master" alt="fork CI"></a>
  <a href="https://github.com/sheergood/swizzin/actions/workflows/os-check.yml"><img src="https://github.com/sheergood/swizzin/actions/workflows/os-check.yml/badge.svg" alt="real installs on Debian 12 and 13"></a>
  <img src="https://img.shields.io/badge/lint-ShellCheck%20%C2%B7%20pyflakes-4c9a2a" alt="ShellCheck and pyflakes">
  <img src="https://img.shields.io/badge/Debian-12%20%7C%2013-a81d33?logo=debian&logoColor=white" alt="Debian 12, 13">
  <img src="https://img.shields.io/badge/status-beta-orange" alt="beta">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sheergood/swizzin" alt="GPL-3.0"></a>
  <img src="https://img.shields.io/github/last-commit/sheergood/swizzin/master" alt="last commit">
</p>

A fork of [swizzin](https://github.com/swizzin/swizzin), the light, modular seedbox installer. Every
app, `box` command and install script from swizzin is kept. The fork adds a rebuilt web panel and
server-side safety. Every change passes CI before it reaches `master`, and full test installs on real
apps run every week, before the fork's own updates are merged and before any upstream update is taken in.

> [!WARNING]
> **Beta.** This fork is maintained by one person and changes often. Installs and `box update` take
> the current `master`; there are no versioned releases yet. Only Debian 12 and 13 are tested by the
> fork. Try it on a spare server first, and back up before switching a server you rely on.

- **Tested:** Debian 12 and 13 (Trixie). A full install with real apps, then `box update`, then real app
  update and rollback cycles.
- **Should work, not tested by the fork:** Ubuntu 22.04 and 24.04. Upstream swizzin supports them, and
  the fork changes little outside the panel.
- **Not recommended:** Debian 11 and Ubuntu 20.04, which no longer get standard security updates.

## Install

As root (`sudo -i` or `su -`):

```bash
bash <(curl -sL https://raw.githubusercontent.com/sheergood/swizzin/master/setup.sh)
```

An existing swizzin server can switch to the fork. Your apps and their settings stay as they are;
`box update` then replaces the panel and adds the fork's background jobs, fail2ban web jails, the
bare-IP rule (only on a server with a domain) and localhost-only Allowed Hosts for Sonarr, Radarr,
Prowlarr and Lidarr (only when they listen on localhost). [FORK.md](FORK.md#rollback) shows how to go
back.

```bash
sudo git -C /etc/swizzin remote set-url origin https://github.com/sheergood/swizzin.git
sudo box update
```

<p align="center"><img src=".github/assets/panel-apps.webp" alt="The panel's Applications card: every app's state, updates, history, rollback and holds" width="100%"></p>

<table><tr>
<td width="50%"><img src=".github/assets/panel-disk-dark.webp" alt="Memory and storage card, dark theme: disk over 30 days, growth forecast and what's using the disk"></td>
<td width="50%"><img src=".github/assets/panel-disk-light.webp" alt="The same card in the light theme"></td>
</tr></table>

<p align="center"><sub>The panel with sample data, in the dark and light themes.</sub></p>

## What the fork adds

- **Panel** ([sheergood/swizzin_dashboard](https://github.com/sheergood/swizzin_dashboard)), with
  light, dark and auto themes:
  - live CPU, network and drive health (SMART, wear, I/O);
  - traffic history and fail2ban security;
  - disk history with a "full in about" forecast and a breakdown of what's using the disk;
  - temperatures of the CPU, board, chipset, memory, drives and the server's controller (IPMI), over
    up to 30 days;
  - app updates with history, one-step rollback and version holds.
- **Security:** fail2ban jails for the panel, nginx logins, File Browser and scanners. On a server with a
  domain, requests to its public IP are refused (LAN and Tailscale addresses, and servers without a
  domain, keep working). Sonarr, Radarr, Prowlarr and Lidarr that listen only on localhost answer only
  to localhost (Allowed Hosts).
- **Debian 13 support,** with fixes for Deluge, qBittorrent and the .NET apps.
- **Safe upstream updates:** changes from swizzin wait 7 days and must pass CI and real installs on
  Debian 12 and 13; anything touching the apps you run also waits for your approval. See [FORK.md](FORK.md).

## Everyday use

```bash
sudo box install <app>    # e.g. qbittorrent, sonarr, jellyfin, fbquantum
sudo box remove <app>
sudo box update           # update swizzin and the panel (run this to get fork updates)
sudo box upgrade <app>    # upgrade one app
box list                  # what can be installed
```

The panel is at `https://your-server/`. Most apps can be updated, rolled back and held from there.

## Code quality

Every push runs [fork CI](https://github.com/sheergood/swizzin/actions/workflows/fork-ci.yml):
- ShellCheck on the scripts the fork touches, and bash syntax checks on every script;
- pyflakes on the Python collectors;
- unit tests for the update check, update history and rollback (run as root, including the symlink
  tricks a user could try), the disk scan, fail2ban jails, Allowed Hosts and the bare-IP block.

[os-check](https://github.com/sheergood/swizzin/actions/workflows/os-check.yml) does a full install on
Debian 12 and 13 with real apps, then runs `box update`, checks every service and page, and runs
real update and rollback cycles. It runs every Sunday, on every upstream update before it reaches
`master`, and before the fork's own updates are merged; its badge shows the latest run on `master`.

## More

- [FORK.md](FORK.md): how the fork differs, how upstream updates are taken in, and how to go back.
- [CHANGELOG.md](CHANGELOG.md): every fork change, newest first.
- [swizzin.ltd](https://swizzin.ltd/getting-started): upstream documentation for the apps and `box`.

There's no public support for the fork yet (issues are closed). Please don't take problems with
the fork to upstream's Discord or issue tracker either: they can't help with the fork's changes. To
leave the fork, see [FORK.md](FORK.md#rollback).

## Credits and licence

swizzin is by [liara](https://github.com/liaralabs) and the
[swizzin contributors](https://github.com/swizzin/swizzin/graphs/contributors). This fork is
maintained by [sheergood](https://github.com/sheergood). Both are free software under the
[GNU GPL v3](LICENSE); the fork's changes are under the same licence.
