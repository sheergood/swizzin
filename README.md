# swizzin · sheergood fork

A fork of [swizzin](https://github.com/swizzin/swizzin), the light, modular seedbox installer. Every
app, `box` command and install script from swizzin is kept. The fork adds a rebuilt web panel and
server-side safety, and it tests every change on real installs before it reaches `master`.

**Runs on** Debian 11, 12 and 13 (Trixie), and Ubuntu 20.04, 22.04 and 24.04. Debian 12 and 13 are
tested with a full install on every change.

## Install

As root (`sudo -i` or `su -`):

```bash
bash <(curl -sL https://raw.githubusercontent.com/sheergood/swizzin/master/setup.sh)
```

An existing swizzin server can switch to the fork; nothing else on it changes:

```bash
sudo git -C /etc/swizzin remote set-url origin https://github.com/sheergood/swizzin.git
sudo box update
```

## What the fork adds

- **Panel** ([sheergood/swizzin_dashboard](https://github.com/sheergood/swizzin_dashboard)), with
  light, dark and auto themes:
  - live CPU, network and drive health (SMART, wear, I/O);
  - traffic history and fail2ban security;
  - disk history with a "full in about" forecast and a breakdown of what's using the disk;
  - app updates with history, one-step rollback and version holds.
- **Security:** fail2ban jails for the panel, nginx logins, File Browser and scanners. Requests to the
  bare server IP are refused, and Sonarr, Radarr, Prowlarr and Lidarr answer only to localhost (Allowed Hosts).
- **Debian 13 support,** with fixes for Deluge, qBittorrent and the .NET apps.
- **Safe upstream updates:** changes from swizzin wait 7 days, pass CI and real installs on Debian 12
  and 13, and anything touching the apps you run waits for your approval. See [FORK.md](FORK.md).

## Everyday use

```bash
sudo box install <app>    # e.g. qbittorrent, sonarr, jellyfin, fbquantum
sudo box remove <app>
sudo box update           # update swizzin and the panel (run this to get fork updates)
sudo box upgrade <app>    # upgrade one app
box list                  # what can be installed
```

The panel is at `https://your-server/`. Most apps can be updated, rolled back and held from there.

## More

- [FORK.md](FORK.md): how the fork differs, how upstream updates are taken in, and how to go back.
- [CHANGELOG.md](CHANGELOG.md): every fork change, newest first.
- [swizzin.ltd](https://swizzin.ltd/getting-started): upstream documentation for the apps and `box`.

Problems with the fork go to [this repository's issues](https://github.com/sheergood/swizzin/issues),
not to upstream's Discord.

## Credits and licence

swizzin is by [liara](https://github.com/liaralabs) and the
[swizzin contributors](https://github.com/swizzin/swizzin/graphs/contributors). This fork is
maintained by [sheergood](https://github.com/sheergood). Both are free software under the
[GNU GPL v3](LICENSE); the fork's changes are under the same licence.
