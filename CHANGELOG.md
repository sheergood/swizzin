# Changelog

## [sheergood-30] (Dec 2 2026)

For the panel's app installs (swizzin_dashboard sheergood-46). `box update` adds all of it.

### Added
- **Install and remove apps from the panel** through a new root helper, `panel-box`. It runs the real
  `box install` or `box remove` as its own systemd job, so a job finishes even if the panel restarts. Only one runs
  at a time, and it waits for any app upgrade, package upgrade or `box` command already running. Output goes to a
  log the panel shows live, and **Cancel** stops a job and finishes any package change it cut short
  (`dpkg --configure -a`), so apt keeps working.
- **49 apps** can be installed from the panel. These are the ones whose installers ask nothing, or whose questions
  the panel answers for you:
  - the torrent clients' version or source, picked in the panel;
  - Plex's claim token, which goes to the installer on stdin, never on a command line, and isn't kept;
  - "disable Emby/Jellyfin/Medusa/… first?", asked in the panel before the job starts.

  The others still ask things only a terminal can answer, or manage the panel itself (nginx, the panel, Let's
  Encrypt, Nextcloud, quota, DuckDNS), and the panel says to use `box` over SSH for them.
- **Removed apps' settings are kept for 14 days.** Before a removal, the app is stopped and the places it keeps its
  settings and data are copied as hard links on the same disk. That is instant and needs no extra space at the
  time. Whatever the remove script deletes stays in the copy, and after installing the app again, **Restore** puts
  it back. If a copy can't be made, nothing is removed. `swizzin-box.timer` deletes copies daily once they are
  14 days old.
- **No more hanging on a question.** Under a panel job, swizzin's `ask` takes its answers from the job, or stops
  with the question instead of waiting forever, and `whiptail` is replaced by a stand-in that does the same.
  "Skip Libtorrent?" and "Skip QT Compile?" are answered *yes* (reuse what's installed) under a panel job.

### Changed
- Restart, power-off, apt upgrades and app upgrades from the panel wait while an install or removal runs.

### Tested
- `test-panel-box.py`: catalogue and refusals; install with options; a question with no answer and `whiptail` both
  stop the job; the claim token never stays on disk; remove keeps a copy, restore puts it back after a new
  install, discard and prune; cancel.
- `test-panel-box-prompts.py`: every question the offered installers and remove scripts can ask, checked by hand.
  A new or changed one, for example from upstream, fails CI until it's reviewed.
- os-check, on real Debian 12 and 13:
  - remove Prowlarr (its "purge?" question answered), with a marker file kept in the copy;
  - install it again and restore its settings: the marker is back and Prowlarr runs;
  - cancel a Jackett install, check dpkg is left consistent, then install Jackett cleanly.

## [sheergood-29] (Dec 2 2026)

### Fixed
- The panel's history charts said "History isn't available yet" after `box update`: `swizzin-metrics.service`
  runs as the `swizzin` user, and `box update` makes `/etc/swizzin/scripts` readable by root only, so the service
  couldn't open its own script and restarted every 10 seconds. It now runs a root-owned copy in
  `/usr/local/libexec/swizzin/` that `box update` keeps current (and restarts the service when it changes); the
  service still runs as `swizzin`, not root. Servers that already have it are fixed by the next `box update`.

### Tested
- `test-metrics-setup.sh`: the service file points at the copy, the copy is root-owned and readable, a changed
  script is copied and the service restarted, removal takes the copy away; in CI the real service starts with
  `/etc/swizzin/scripts` root-only, as on a server after `box update`.

## [sheergood-28] (Dec 1 2026)

For the rebuilt panel (swizzin_dashboard sheergood-39 and 40). `box update` adds all of it.

### Added
- **Metrics history** for the panel's charts (5 minutes to 30 days): `swizzin-metrics.service` reads CPU (user,
  system, I/O wait, steal), load, memory and cache, swap, network on the default route, physical-disk throughput and
  running/blocked processes every 5 seconds. It keeps 48 hours of readings, 30 days of minutes, 400 days of hours and
  daily figures for good in `/var/lib/swizzin/metrics/metrics.sqlite3`. It runs as the panel's own `swizzin` user,
  not root, at the lowest priority, and uses about 0.02% of a CPU and 16 MB of memory.
- **fail2ban record:** the fail2ban snapshot lists every address banned right now with when its ban ends (permanent
  bans included) and each jail's settings, and keeps an all-time ban ledger (`/var/lib/swizzin/f2b-ledger.sqlite3`)
  that outlives fail2ban's own 8-day history. The collector talks to fail2ban's socket directly: about 10× less CPU.
- **Memory slots:** the host collector records how many memory slots the board has, so the panel can say
  "2 of 4 populated".
- **Root helpers for the panel's buttons**, each the only way the panel can do that job, each checking every
  argument itself:
  - `panel-f2b`: unban, ban, a jail's ban time / find time / retries, and the never-ban list. fail2ban checks every
    change and it is rolled back if refused. The jails can't be switched off.
  - `panel-apt`: refresh the package lists, list pending updates, and run `apt-get upgrade` (never `dist-upgrade`,
    never removes packages) as its own background job with a log and state the panel shows.
  - `panel-power`: restart or power off one minute ahead with a message naming who asked (cancellable), clear the
    page cache, and the CPU governor / power profile.
- Each helper gets a sudo rule only once the installed panel uses it, so servers with an older panel keep exactly
  the rules they have.

### Fixed
- The panel's sudo rules were refused entirely on systems with sudo-rs (the default sudo on newer Ubuntu), because
  sudo-rs doesn't know the three logging settings at the top of the file. They're now left out there; the rules
  themselves are the same. The warning also says why visudo refused the rules.

### Changed
- Removing the panel also removes the system update state and log. fail2ban settings made in the panel, and the
  ban ledger, stay.

### Tested
- New: `test-metrics-collect.py` (roll-ups, retention, counter resets, clock jumps, damaged or replaced database,
  a real run), `test-metrics-setup.sh`, `test-f2b-live.sh` (real fail2ban), `test-panel-helpers.sh` (every helper
  against a private fail2ban server and fake apt/systemd/shutdown, refusals, rollbacks, locks),
  `test-host-collect.py`. Extended: `test-f2b-collect.py`. Fork CI also checks every helper refuses bad input.

## [sheergood-27] (Dec 1 2026)

### Fixed
- **fail2ban:** a browser tab still using an old password (after `box chpasswd`) no longer gets your own
  address banned from the whole site. Before counting a wrong password at nginx's login, the
  `swizzin-nginx-auth` jail asks `panel-f2b-known-ip`: an address that got a real answer as a named user at
  that same page in the last 24 hours isn't counted. That took the right password, so someone guessing
  can't qualify, and a made-up login header sent to a page without nginx's login doesn't count.
- **Sonarr, Radarr, Prowlarr, Lidarr updates from the panel:** an update that takes more than about two
  minutes (slow download or restart) is waited for and recorded as done, with its Roll back copy. Before,
  it was recorded as "unchanged", the copy was dropped, and the next check said "Updated outside the
  panel". An update the app's own updater gives up on now shows as failed about a minute after the app
  restarts on its old version, not after 15 minutes.
- **Interrupted upgrades:** an app upgrade that is stopped part way (it hangs and reaches the one-hour
  limit, or its job is stopped) puts the previous version and its data back and records "The upgrade was
  interrupted; the previous version was put back". Before, the app was left half upgraded. The job now
  gets 15 minutes to do that when it's stopped.

### Docs
- FORK.md says what the fork changes outside the panel: the fail2ban web jails, the bare-IP rule and
  Allowed Hosts.

### Tested
- `test-fail2ban.sh`: the jail asks `panel-f2b-known-ip`; a stale password at a page signed in to
  earlier is let off (IPv4 and IPv6); guessing, a sign-in older than 24 hours, a made-up header on a page
  without nginx's login, and bad input aren't. Also checked with a running fail2ban: the stale address
  stays unbanned, a guesser is banned.
- `test-upgrade-lib.py`: slow *arr updates against a fake API on a fake clock (done after 200 s, failed
  promptly after a restart on the old version, unchanged without a restart), and the updater process check.
- `test-upgrade-run.sh`: an upgrade script that hangs and is stopped puts the old program and data back.
- os-check prints disk space, memory and dpkg's log when an install says "Apt failed", for the
  intermittent qBittorrent failure on Debian 13.

## [sheergood-26] (Dec 1 2026)

### Security
- The panel could start an app as root: `panel-systemctl` accepted template units such as
  `autobrr@root`, and most swizzin templates run as `User=%i`. It now refuses an instance that is a
  system account (uid outside 1000-60000, or a number), plus `debug-shell` and `autovt@`.
- The update check ran, as root, programs a user can change (`~/bin/filebrowser`, and
  `/opt/navidrome`, which its installer gives to the master user). A program is now run as the one
  user who can change it, as nobody when several can, and as root only when nobody else can.
- Roll back, and the restore after a failed upgrade, could be made to delete another user's files: an
  item that didn't exist when the copy was taken was removed through a symlinked settings folder. The
  whole path is now checked without following symlinks, and only its single owner's files are touched.
- FileBrowser Quantum's private socket was open to every user on the server (they're all in
  `www-data`): passwords could be tried without nginx or fail2ban seeing them, and on older setups
  (config 2 and 3) anyone could sign in as the master. Only nginx's user can now connect (its own
  `fbquantum-sock` group, and Quantum trusts only that uid). Config version 5.
- FileBrowser Quantum's upgrade and update kept their rollback copies at fixed names in `/tmp`, which
  a user could plant; they now use a private folder made for each run, and only restore what that run
  copied.
- Disk-usage scan: a user's download or settings folder counts only when it's in that user's home or
  owned by them, so a symlink or client setting can't make root measure, and show, other users' folders.
- SMART files (they include serial numbers) are no longer world-readable: 0640 root:swizzin.

### Fixed
- **Bare-IP block:** applied only when the server has a domain, and never to LAN, Tailscale/CGNAT,
  link-local or private IPv6 addresses. Servers without a domain, or reached by their LAN address, get
  the panel and apps back on the next `box update`. Let's Encrypt setup applies the rule right away.
- **fail2ban:**
  - the scanner jail only counts well-known attack paths at the root of the site; files named `.env`
    or `.git` in Nextcloud, File Browser or Quantum no longer get a household banned, PROPFIND is
    ignored, and Outlook's autodiscover isn't treated as an attack;
  - the web jails keep the admin's own `ignoreip` from `jail.local`;
  - fail2ban keeps 8 days of ban history (`fail2ban.d/swizzin-panel.conf`; your `fail2ban.local`
    still wins), so the Security card's "7 days" really covers 7 days.
- **Allowed Hosts:** set on Sonarr, Radarr, Prowlarr and Lidarr only when they listen on localhost.
  Apps you reach directly (BindAddress `*` or a LAN IP, a remote Overseerr) have swizzin's list taken
  out again, and Lidarr's install without nginx no longer writes it.
- **App updates in the panel:**
  - the update check leaves an app alone while its upgrade or rollback runs, so it can't undo a
    rollback or delete the Roll back copy;
  - a panel upgrade is no longer also logged as "Updated outside the panel", and history records the
    version actually installed, even when the check after it fails;
  - an update isn't started when there's no room for a full copy of the app's data (the message says
    how much to free), so a failed upgrade can't put the old program on migrated data;
  - an upgrade that installs nothing new is recorded as unchanged and keeps the existing Roll back copy;
  - rolling back Sonarr, Radarr, Prowlarr or Lidarr removes the newer version's `-wal`/`-shm`, so it
    isn't replayed into the restored database; FileBrowser Quantum's upgrade stops it before copying
    and restores its database together with its WAL;
  - Hold and Release report failures (exit 1 with the reason) instead of a bare exit or a false
    "released"; the rollback copy's `meta.json` is written atomically.
- **Panel:** a panel update that doesn't start is rolled back with its Python packages, and that
  version isn't tried again until a newer one is out. `box update` brings the background jobs' unit
  files up to date on existing servers, without changing which ones you turned off.
- **FileBrowser Quantum:** `box update` migrates older setups even on servers without the panel
  (`scripts/update/fbquantum.sh`).
- **Collectors:**
  - the disk-usage scan only counts folders on the filesystem it reports: a library on a mergerfs pool
    or rclone remote no longer shows as "Media" on the root disk, and root no longer runs `du` there;
  - a disk that isn't mounted for a run keeps its 90-day history;
  - disk and temperature history recover after the clock was once far ahead: roll-ups, samples and
    rescans resume, and `recent.jsonl` is always trimmed to 48 hours;
  - a sensor keeps its own crit/max limit once the reading passes it (also "Hottest core"), instead of
    falling back to a higher default;
  - a category folder inside another one (`/var/log` in `/var`) isn't listed twice;
  - every `smartctl` call has a time limit, and the SMART job 20 minutes, so a dying disk can't stop
    drive updates; disks behind two RAID controllers get one file each (`hw-<controller>-<type>-<n>.json`).
- **upstream-sync:** `master` and `custom` move together in one atomic push, to the exact commit CI
  and os-check tested.

### Tested
- New: `test-smart-collect.sh` (hangs, two controllers, file modes) and `test-panel-rollback.sh`
  (packages back, failed commit remembered).
- Extended, each with cases that fail on the old code: `test-upgrade-lib.py` (symlink deletion trick,
  job lock, no space, no-op, journals), `test-upgrade-run.sh`, `test-panel-updates.py` (runs as the
  owner), `test-disk-collect.py`, `test-sensors-collect.py`, `test-bare-ip.sh`, `test-fail2ban.sh`,
  `test-servarr-hosts.sh`, `test-sensors-setup.sh`, `test-upstream-merge.sh`, `test-fbquantum.sh`
  (socket access, nginx reload, v4 to v5 migration, rollback with WAL), and the `panel-systemctl` cases
  in fork CI.

## [sheergood-25] (Nov 29 2026)

### Fixed
- `box update` on a server with a management controller (IPMI) could stop at "Adding temperature
  history for the panel" with "dpkg database is locked by apt-get" when another apt (for example
  unattended-upgrades) was running. Installing `ipmitool` then aborted the whole step, so the temperature
  timer was never created. Now:
  - the timer is created first, so the history always starts;
  - the `ipmitool` install waits up to 5 minutes for the package lock to be free;
  - if it still can't install, that only leaves out the controller's sensors (with a warning), and the
    next `box update` installs it and loads the controller's drivers.

### Tested
- `test-sensors-setup.sh` (fork CI, as root): with the lock busy and an `apt_install` that exits like the
  real one, setup still finishes, writes and enables the timer, and runs the driver check.

## [sheergood-24] (Nov 29 2026)

### Added (with the panel's sheergood-29)
- **swizzin-sensors.timer** runs `panel-sensors-collect` every 2 minutes at the lowest CPU and disk
  priority. It reads, without writing anything to the hardware:
  - the kernel's sensors: CPU (coretemp, k10temp), board chips (nct67xx, it87, f718xx), chipset (PCH),
    memory modules (jc42, spd5118), network cards and GPUs;
  - the server's management controller (Dell iDRAC, HPE iLO, Supermicro and others) through
    `ipmitool sdr`, when the server has one. Sensors are grouped by name and by IPMI entity, so Dell's
    "Temp" sensors count as CPU 1 and CPU 2, HPE's "P1 DIMM" as RAM and Supermicro's "VRM" as board;
  - drive temperatures from swizzin-smart.timer's SMART files (the drives aren't asked again).
- Readings that can't be real are dropped: 0°C or less, 125°C or more (an unconnected input reads 127),
  "disabled" or "no reading" controller sensors, and the low/medium/high CPU states some Supermicro
  boards report instead of a number. Per CPU it keeps the package and the hottest core.
- Files in `/var/lib/swizzin/sensors` (0640 root:swizzin): the latest reading, 48 hours of readings,
  and per hour each sensor's lowest, average and highest for 31 days (about 1 MB for 10 sensors).
- On setup it checks which read-only sensor drivers the machine needs, loads them and lists them in
  `/etc/modules-load.d/swizzin-sensors.conf` for later boots:
  - nothing on a virtual machine or container;
  - on a server with a management controller, only `ipmi_si` and `ipmi_devintf` (and installs
    `ipmitool`); board-chip drivers are left alone there;
  - otherwise it tries nct6775, it87 and f71882fg and keeps only those that find a chip with real
    readings, unloading the rest. Re-run with `sudo python3 /etc/swizzin/scripts/panel-sensors-collect --probe`.
- It's set up on install and on `box update`, and removed with the panel (with its driver list).

### Tested
- `test-sensors-collect.py`: the Intel DH67BL's real readings (AUXTIN 127 and the 0°C inputs dropped,
  PECI as CPU, PCH as chipset), Dell, HPE and Supermicro controller output, unlabelled chips, the
  hourly lowest/average/highest exactly right, 48-hour and 31-day limits, file permissions, and the driver
  check on a VM, a server with a controller and a board with a chip.
- os-check on Debian 12 and 13: the collector runs, the panel user can read the files, nothing is loaded in
  a container, and the panel reads them.

### Docs
- FORK.md: the Temperatures row, the new timer in the "stop the collectors" command, and how to re-check
  the drivers.

## [sheergood-23] (Nov 28 2026)

### Docs
- README rewritten for the fork: what it adds, how to install or switch to it, everyday commands,
  where problems go, and credits to swizzin and its contributors (GPL v3 kept).
- FORK.md: the "stop the fork's collectors" command lists all five timers.
- README: swizzin logo, CI / real-install / lint / licence badges, panel screenshots (sample data,
  dark and light) and a "Code quality" section saying what every push is checked with.
- README: lighter logo on GitHub's dark theme; testing claims corrected (full test installs run weekly,
  before upstream updates and for each release, not on every push).

### Added (with the panel's sheergood-27)
- **swizzin-disk.timer** runs `panel-disk-collect` every 3 hours at the lowest CPU and disk priority:
  - It records used, size and available for each filesystem the panel lists. 90 days are kept, and
    the panel draws the last 30 and works out growth and "full in about" from them.
  - Every 6 hours it measures what fills each filesystem: downloads (from qBittorrent, Deluge,
    rTorrent and Transmission's own settings), media libraries (Sonarr, Radarr and Lidarr root
    folders, Plex and Jellyfin libraries), Plex/Jellyfin data, apps and their settings, other home
    files, logs, system, and other.
  - One `du` run covers everything: folders inside other folders come first, then downloads. So
    categories never overlap, hard links are counted once, and categories plus other equal the used
    space df reports.
  - Users' config files are read without following symlinks, and a download or library folder set
    to `/` (or another system folder) is ignored.
- It's set up on install and on `box update`, and removed with the panel.

### Tested
- `test-disk-collect.py` with the real `du` on a test folder tree: the sums add up exactly, hard links
  are counted once, nested folders are handled, a symlinked config isn't read, and history spacing
  and age limits hold.
- os-check on Debian 12 and 13: a real scan after installing your apps; the logs and Jellyfin
  categories match a separate `du` of those folders.

## [sheergood-22] (Nov 28 2026)

### Added (with the panel's sheergood-26)
- **Update history.** Every update, rollback and hold made from the panel is recorded, and so is
  every version change the 6-hourly check sees that the panel didn't make (by `box`, apt or the app
  itself). Each entry has who did it, how long it took, the reason it failed, and its log. The last
  200 entries are kept in `/var/lib/swizzin/upgrades/history.json` (root writes it, the panel reads it).
- **Roll back.** Before each update from the panel, a copy of the app's program and its data is
  taken. After a good update that copy is kept until the next one, and Roll back puts both back.
  - Rollback is available for autobrr, Filebrowser, FileBrowser Quantum, Navidrome, Netronome, Plex,
    Jellyfin, Sonarr, Radarr, Prowlarr and Lidarr. Plex and Jellyfin get their package and databases back.
  - A rollback first copies the current version. If the app doesn't come back up, the current version
    is put back.
  - The app is held afterwards, so it doesn't update straight back.
  - Rollback is refused if the app changed since that update, for example if it was updated outside
    the panel.
- **Hold / Release.** A held app isn't offered updates and Update all skips it. Plex, Jellyfin, Ombi
  and Emby are also `apt-mark hold`, so `apt upgrade` leaves them alone too.
- Sonarr, Radarr, Prowlarr and Lidarr updates from the panel now run as a root job like the other
  apps. That's what lets a copy be taken first and survive a panel restart. The app's own updater
  still installs the update.
- `panel-upgrade` gained `features`, `rollback`, `hold`, `release`, `--major` and `--by`, and still
  checks every argument. A panel older than this keeps working exactly as before.

### Security
- The upgrade job used to copy files in users' home folders as root (`cp -p`). On a shared box, a
  user could plant a symlink there to read root-only files or overwrite system files during a
  restore. Files in folders a user owns are now read and written by a process running as that
  user, which opens files without following symlinks. A file whose folder changed owner since the
  copy isn't written at all.

### Tested
- `test-upgrade-lib.py` (as root): copy, keep, check, restore and undo, a live SQLite copy, the
  symlink and ownership tricks, history limits and cleaning, holds, and Servarr updates against a
  fake API (installs, a major version needs confirming, the updater's failure reason comes through).
- `test-upgrade-run.sh`: a good upgrade, a failed rollback undone, a rollback, a held app refused,
  a broken upgrade restored, and an apt no-op.
- os-check on real Debian 12 and 13 installs:
  - autobrr: upgrade, then roll back;
  - Jellyfin: its packages and databases copied and put back;
  - Prowlarr: an older version updated by its own updater from the panel, then rolled back to it.

## [sheergood-21] (Nov 28 2026)

### Added
- **Debian 13 (Trixie) is supported.** `setup.sh` accepts it and `box update` no longer sends
  Trixie servers to the end-of-life branch. A real install on Debian 12 and Debian 13 passes for
  autobrr, Deluge, Filebrowser, FileBrowser Quantum, Jellyfin, Prowlarr, qBittorrent, Radarr,
  Sonarr, the panel, nginx, Let's Encrypt (acme.sh) and fail2ban with swizzin's web jails, plus
  `box update` afterwards.
- `os-check` now requires both releases to pass, including on upstream updates before they reach
  `master`. It tests those apps by default.
- Deluge and Jellyfin are on the `PROTECTED_APPS` list, so upstream changes to them wait for
  your approval.

### Fixed (Debian 12 and 13)
- **New Deluge installs never started** (`deluged@` and `deluge-web@` failed, `/deluge` gave 502).
  - fpm 1.17 (October 2025) builds Python packages with pip, which put Deluge's programs in
    `/usr/local/bin` instead of `/usr/bin`. swizzin now installs fpm 1.16.0, and swaps a newer
    fpm for it. An older fpm already on a server is left alone.
  - When the deluge-torrent.org clone failed, the GitHub fallback cloned into the wrong folder.
  - A failed build or package install still printed "Deluge installed". It now stops with an
    error, and the build checks that the libtorrent Python binding really loads.
- **Installs could fail with "Could not get lock /var/lib/apt/lists/lock"** when apt-daily or
  another apt ran at the same time. `apt update` now waits up to 5 minutes for it.
- Prowlarr, Radarr and Lidarr installs retry their download 3 times and treat an HTTP error as a
  failed download. A bad response used to show up as "Failed to extract".

### Fixed (Debian 13 only; Debian 12 builds exactly as before)
- Deluge's libtorrent binding didn't load ("undefined symbol: ZSTD_initCStream"). Trixie's
  static OpenSSL library needs zstd, so it is now added to the link, but only where OpenSSL needs it.
- Deluge 2.0 and 2.1 use Python's `cgi` module, which Python 3.13 removed. Choosing them on
  Python 3.13 or newer installs Deluge 2.2 instead, with a warning. The "Repo" choice is unchanged.

### Test machine (os-check only)
- Frees disk space first, because compiling Deluge and qBittorrent needs several GB. qBittorrent's
  "Apt failed" on Trixie was a full disk.
- Packages start their services like on a normal server. The Debian image's `policy-rc.d` had
  stopped fail2ban from starting.

## [sheergood-20] (Nov 28 2026)

### Changed
- **Upstream updates must also pass a real install before they reach `master`.** `upstream-sync`
  runs `os-check` on the merged result: a fresh install, your apps and `box update` in a Debian 12
  container, with every service running. An update that breaks any of it isn't promoted.
- `os-check` also runs every Sunday on `master`. Debian 12 must pass; Debian 13 is reported but
  doesn't fail the run. Plex's service row is shown as not checkable in a container, because
  Plex's package skips creating its service there.

## [sheergood-19] (Nov 28 2026)

Found by the new `os-check` test (real installs in Debian 12 and 13 containers).

### Fixed
- **Plex's apt repository was retired, which broke `apt update` and so `box update` and every
  app install.** Plex moved to `https://repo.plex.tv/deb/` with a new signing key
  (`PlexSign.v2.key`) in Feb 2026. The old `downloads.plex.tv/repo/deb` now answers 404.
  - New Plex installs use the new repository.
  - `box update` moves existing servers off the old one (`scripts/update/06-plex-repo.sh`)
    before it first runs apt. Removed files are backed up to `/root/swizzin/backups/plex-apt/`.
  - swizzin's own Plex update step used to rewrite any address containing `/deb/` back to the
    old repository, and Plex's new address contains `/deb/`. That rewrite is gone.
- **`QBITTORRENT_VERSION=latest` (unattended installs) failed.** It picked qBittorrent 5.3, which
  the installer refuses ("should be between 4.1 and 5.1"). It now picks the newest version the
  installer can build (5.1.4 today).

### Debian 13 (Trixie) groundwork
None of these changes anything on Debian 12, and Trixie is still not on the supported list.
- `software-properties-common` and `apt-transport-https` are installed only where the release
  still has them.
- Sonarr, Radarr, Prowlarr and Lidarr crashed at start on Debian 13 ("Couldn't find a valid ICU
  package"). The release's `libicuNN` is now installed when no version is present.

## [sheergood-18] (Nov 28 2026)

### Added
- **`os-check` workflow: does swizzin work on a Debian release?** (Actions → os-check → Run
  workflow). It runs in a throwaway Debian container with systemd:
  1. a real fresh install from this checkout (swizzin, nginx, panel);
  2. each app one by one (by default autobrr, Filebrowser, Prowlarr, Radarr, Sonarr, qBittorrent
     and Plex);
  3. `box update`;
  4. a check that every service runs and answers through nginx.

  Debian 12 runs the same test as a control. Debian 13 (Trixie) isn't on swizzin's supported
  list, so it is allowed in the test copy only; nothing about supported releases changes for
  servers. Each step is recorded, failed ones too, and the logs are kept as a download for 14
  days.

## [sheergood-17] (Nov 28 2026)

### Changed
- **The upstream sync follows a protocol with parameters** (`.github/upstream-sync.conf`,
  documented in FORK.md, "Upstream updates"). Before, any upstream change that merged and passed
  CI went to `master` the same week.
  - **Quarantine:** upstream commits are taken only once they're 7 days old
    (`QUARANTINE_DAYS`), so the author's own fixes and reverts arrive with them.
  - **Approval** for risky updates. They're merged and tested but wait for you when they:
    - change code `box update` runs on every server (`REVIEW_PATHS`);
    - touch an app you run (`PROTECTED_APPS`);
    - change a file this fork changed too, even when the merge was clean;
    - remove an app.

    The issue lists the reasons, the CI result and a one-line approve command. An approval is
    for one exact upstream commit, which is merged and tested again before it's promoted.
  - **Rollback point:** each promotion tags the previous `master` as `pre-sync-<date>-<commit>`
    and the result as `sync-<date>-<commit>`.
    `SWIZ_GIT_REF=tags/pre-sync-… box update` puts a server back.
  - The same update waiting for approval is reported once, not every week.
- CI tests every sync rule on throwaway repositories (`.github/scripts/test-upstream-merge.sh`,
  14 cases): quarantine, partly-young updates, core, protected-app, overlapping-file and
  app-removal triggers, conflicts, workflow changes, approval of the exact commit, and refused
  approvals.

## [sheergood-16] (Nov 28 2026)

Review of everything the panel can do as root, with fixes.

### Security
- **`panel-systemctl` controls services only.** It refuses targets, sockets, mounts and timers,
  so a compromised panel can no longer `start reboot.target` or `poweroff.target` and take a
  remote server down. It also refuses the units a remote server needs to stay reachable and
  intact: rescue/emergency/halt/poweroff/reboot/kexec services, user managers, network, time and
  RAID services, rsyslog/auditd/apparmor, and swizzin's own collector and upgrade jobs. The app
  units the panel uses are unaffected.
- The fail2ban snapshot (`/var/lib/swizzin/fail2ban.json`, with banned and failing addresses) is
  readable by the panel only (root:swizzin 0640), no longer by every user on the server.

### Fixed
- **Rolling back an app after a failed upgrade could leave the old program with a database the
  new version had already changed.**
  - autobrr, Filebrowser, Navidrome and Netronome are now stopped first, so their program and
    their database (with its `-wal`/`-shm` files) and config are copied in a consistent state.
  - If the app doesn't come back up, both go back together.
  - The data copy is skipped, with a note in the log, when the disk is short of space.
  - An interrupted job starts the apps it stopped again.
- **A package upgrade that installed nothing was reported as done.** This could happen if apt
  couldn't refresh the app's repository, or if Emby's script found nothing newer. Plex,
  Jellyfin, Ombi and Emby now count as upgraded only when the package version actually changed;
  otherwise the card says "Nothing newer was installed".
  - The app's repository refresh is retried while another apt run holds the lock.
- **Two quick clicks could start two upgrades at once.** `panel-upgrade` now holds a lock from
  its checks until the job is queued.
- The check after an upgrade runs through `swizzin-updates.service`, so it never runs twice at
  the same time as the timer or Check now.

### Checked
- CI runs `panel-upgrade-run` end to end with faked services, packages and upgrade script:
  - a good upgrade keeps the new program and data;
  - a broken upgrade puts back the old program and its old database;
  - an apt no-op is reported as failed;
  - the app is never left stopped.
- CI checks that `panel-systemctl` refuses targets, sockets, bad names and the protected units.

## [sheergood-15] (Nov 28 2026)

### Fixed
- **The bare-IP rule (sheergood-14) did nothing on servers set up with Let's Encrypt, while
  reporting success.**
  - swizzin's Let's Encrypt setup changes the default site's `server_name _;` to the domain, and
    the rule only looked for `server_name _;`. The bare IP kept serving the panel login.
  - The rule now goes after the `server_name` line of every server block in the default site,
    whatever the name. That file holds the default server, which is where bare-IP requests land.
  - Success is reported only when every block has the rule; otherwise nothing is changed and it
    says so.
  - The scratch copy used while editing lives in /tmp, never in `sites-enabled`, which nginx
    loads wholesale.
- CI covers a Let's Encrypt style default site and one where only some blocks have the rule.

## [sheergood-14] (Nov 28 2026)

### Added
- **Requests made to the server's bare IP address get no answer.** nginx closes the connection
  (444) on `http://<ip>/` and `https://<ip>/`, IPv4 and IPv6, so bots scanning IP ranges never see
  a page or a login.
  - Every domain is unaffected, however many there are, because only the address form of the
    name is matched.
  - Loopback (`127.0.0.1`, `::1`) keeps working for the server's own tools.
  - Ping and SSH aren't nginx, so they're unaffected too.
  - Applied to swizzin's default site by `box update` and by fresh nginx installs. The change is
    kept only if nginx accepts it; otherwise the previous files come back.
  - To allow bare-IP access again: `touch /etc/nginx/snippets/swizzin-bare-ip.allow`, then
    `box update`.
- **The Security card can show which addresses are "failing now"** (dashboard sheergood-23).
  `panel-f2b-collect` reads fail2ban's own "Found" lines from its log. It counts an address's
  failures within each jail's findtime, after that address's last ban, and leaves out addresses
  that are banned right now.
- CI:
  - Bare-IP rule against swizzin's real default site: domains and loopback served, bare
    IPv4/IPv6 closed on both ports, the opt-out works, and a second run changes nothing.
  - "Failing now" parsing tests.

## [sheergood-13] (Nov 28 2026)

### Added
- **Sonarr, Radarr, Prowlarr and Lidarr answer only to localhost (Allowed Hosts).** This clears
  their new "Allowed Hosts is not configured" warning. These Servarr releases (Sep 2026 on) check
  the Host header of every request.
  - nginx passes `Host: 127.0.0.1` to them, instead of the site name the browser used, and no
    longer sends `X-Forwarded-Host`. All your domains and the server IP keep working without
    being listed.
  - The apps' own redirects, such as a login page, are turned back into a path on your site.
  - `config.xml` gets `<AllowedHosts>localhost,127.0.0.1</AllowedHosts>`, and each app is
    restarted once to read it.
  - The apps add `[::1]` and the machine name themselves. A request with any other Host is
    refused with HTTP 400.
  - The panel, the update check and app-to-app connections already use 127.0.0.1.
- Done by `box update` (`scripts/update/servarr-hosts.sh`) and by the install templates.
  - Only configs that still have swizzin's own lines are changed. An Allowed Hosts list you set
    yourself is left alone.
  - nginx must pass `nginx -t`, and the app must answer on 127.0.0.1 after its restart.
    Otherwise the previous file is put back.
  - It never fails `box update`.
- **App updates for more apps.** Only apps swizzin still maintains and whose project released in
  the last 6 months are included:

  | Apps | Updated by |
  |---|---|
  | Navidrome, Netronome, Emby, The Lounge | their swizzin upgrade scripts |
  | Jellyfin, Ombi | their own apt repositories (only their packages) |
  | Lidarr | its own updater (API v1); `arr.json` now includes it |

  Navidrome and Netronome keep the previous program and restore it if the app doesn't come back
  up.
- **Torrent apps are shown, never upgraded:** qBittorrent, rTorrent, ruTorrent, Flood,
  Transmission and qui. A torrent app whose installed version can't be read is simply left off.
  `panel-upgrade` refuses them.
- Not included:
  - Older than 6 months: Mylar, jfa-go, Airsonic, Quassel, Shell In A Box, Deluge, Organizr.
  - Their upgrade script only migrates old installs, or asks questions: NZBGet, NZBHydra2.
  - Rebuilds their Python environment (too invasive to run from a button): SABnzbd.
  - They update themselves: Bazarr, Jackett, Tautulli, Medusa, SickChill, SickGear, Netdata,
    Nextcloud.
- CI:
  - The Allowed Hosts changes pass `nginx -t`, both the new templates and old configs patched
    in place.
  - Through nginx, any site name or IP reaches the app as 127.0.0.1, and redirects stay on the
    site.
  - The `config.xml` variants are handled, and the admin's own list is kept.
  - New update-check tests: GitHub apps, apt apps, Lidarr, and torrent apps left off.

## [sheergood-12] (Nov 28 2026)

### Added
- **fail2ban now blocks password guessing and scanners on the web side.** SSH's own jail is left
  exactly as it was. Every new jail bans on ports 80/443 only, and bans double for repeat
  offenders, up to 1 day.

  | Jail | What it catches | Ban after | First ban |
  |---|---|---|---|
  | `swizzin-panel` | wrong panel passwords | 8 in 10 min | 1 h |
  | `swizzin-nginx-auth` | wrong passwords for apps behind nginx's login (Sonarr, Radarr, Prowlarr, autobrr…) | 10 in 10 min | 1 h |
  | `swizzin-filebrowser` | wrong passwords at Filebrowser's and FileBrowser Quantum's own login pages, which nginx's login doesn't cover (read from nginx's access log) | 8 in 10 min | 1 h |
  | `swizzin-scan` | requests for well-known attack paths (`wp-login.php`, `.env`, `.git/`, phpMyAdmin, `cgi-bin/`, phpunit…) that got an error answer | 2 in 1 h | 1 day |

  - `swizzin-panel` reads `/var/log/swizzin-panel/auth.log`, which the panel writes (dashboard
    sheergood-20).
  - `swizzin-nginx-auth` uses fail2ban's stock `nginx-http-auth` filter, so a first visit
    without a password never counts.
  - The jails cover the site whether it's reached by its domain or the server's IP address:
    nginx serves both with the same site (`server_name _`), so it's the same logs and the same ban.
- Your own address can be kept from ever being banned:
  `/etc/fail2ban/jail.d/swizzin-web.local` with `[DEFAULT]` and `swizzin_ignoreip = <ip>`.
  Loopback is always kept.
- The jails are installed by `box update` and the panel install, and removed with the panel.
  Each jail sets `backend = auto`, because Debian's default `backend = systemd` would never read
  these log files.
- **Safety:**
  - The files are only replaced when they change.
  - fail2ban must pass its own config test (`fail2ban-client -t`), reload, and then report the
    new jail.
  - If any of that fails, the previous files are put back and fail2ban is reloaded as it was.
- CI:
  - fail2ban accepts the jails.
  - Each filter matches only the attack lines in a sample log, including wrong Filebrowser and
    Quantum logins. It doesn't match successful logins, normal traffic,
    `.env` inside a query string, attack paths that were answered with 200, attack paths in a
    referrer, or first visits without a password.
  - A second run changes nothing, and remove leaves nothing behind.

## [sheergood-11] (Nov 28 2026)

### Added
- **App updates for the panel.** `panel-updates-check` (root) runs every 6 hours from
  `swizzin-updates.timer`, and when you press **Check now** in the panel. It compares each
  installed app with its newest release and writes `/var/lib/swizzin/updates.json`
  (root:swizzin 0640), with release notes cut to about 4000 characters. Sources:
  - autobrr, Filebrowser, FileBrowser Quantum: GitHub releases.
  - Plex: Plex's own apt repository. Only that list is refreshed; no other apt source is touched.
  - Sonarr, Radarr, Prowlarr: the app's own update API.
  - qBittorrent: GitHub tags (stable `release-x.y.z` only).

  The check installs nothing. A failed lookup, such as GitHub's hourly limit or an app being
  down, keeps the last good answer for that app and records why.
- **`panel-upgrade`**: the only upgrade command the panel may run through sudo.
  - It accepts `check` or one of `autobrr`, `filebrowser`, `fbquantum` and `plex`, and only an
    installed one.
  - It refuses while another upgrade or any `box` command is running.
  - It starts the work as a separate systemd job (`swizzin-upgrade-<app>`), so the upgrade
    finishes even if the panel restarts.
- **What that job (`panel-upgrade-run`) does:**
  - It runs the app's own swizzin upgrade script directly, not `box upgrade`, which would first
    run a full `box update`. For Plex it runs `apt-get install --only-upgrade plexmediaserver`,
    keeping your config files.
  - It keeps the previous program file and checks that every service that was running before
    is running again 8 s later. If one isn't, it puts the previous version back and restarts it.
  - Progress and output go to `/var/lib/swizzin/upgrades/<app>.json` and `.log` (root:swizzin
    0640). The log keeps the last 400 lines with colour codes removed.
  - If the job is killed part-way, it is marked failed rather than left "running".
  - When it ends, it re-runs the update check.
- Sonarr, Radarr and Prowlarr update themselves through their own API, with no root step.
  qBittorrent is never upgraded by these scripts.
- `panel-host-collect` also shares Prowlarr's local address and API key in `arr.json`.
- `panel_sudoers` adds `panel-upgrade` only when the installed panel uses it
  (`core/updates.py`). The file is still validated with `visudo` before it replaces the current
  one.
- `box update` installs the timer on servers that don't have it yet, and removing the panel
  removes the timer, `updates.json` and the upgrade logs.
- CI:
  - shellcheck (warnings too) on the new scripts.
  - Tests for the update check with every source faked.
  - Checks that `panel-upgrade` refuses anything outside its list, including qBittorrent,
    Sonarr, `autobrr;id`, `../x`, an empty name and two arguments.

## [sheergood-10] (Nov 28 2026)

### Fixed
- **`box update` could leave FileBrowser Quantum unable to log in.** It refreshed Quantum's nginx
  config to the newest setup (own login page) but not Quantum's own config, which only
  `box upgrade fbquantum` moved. Servers still on an earlier setup (Nov 27 single sign-on) ended
  up with the two out of step. `box update` now runs the full, rollback-protected upgrade whenever
  Quantum's config is older, and only refreshes nginx when it's already current.
- **Release check failures are explained.** When GitHub refuses the release lookup (usually its
  limit of 60 anonymous API calls an hour per IP) or can't be reached, install/upgrade say so
  instead of "no stable release found"; `box upgrade fbquantum` then changes nothing, or applies
  only pending setup changes and keeps the installed version.
- **CI**: the FileBrowser Quantum end-to-end test failed with HTTP 403 when GitHub's anonymous API
  limit (shared by all jobs on a runner IP) was used up. It now uses the workflow's own token and
  stops with a clear message if the release list can't be fetched.

## [sheergood-9] (Nov 28 2026)

### Removed
- qBittorrent/autobrr discovery and the Discord crash alert (sheergood-8), on request: not needed.
  `box update` cleans up servers that updated in between: removes `swizzin-panel-alert.service`
  and the panel's OnFailure drop-in, deletes the panel's saved alert settings (including the
  Discord webhook) and racing data, and rewrites `/var/lib/swizzin/arr.json` without the
  qBittorrent and autobrr entries.
- Kept from sheergood-8: `panel_host_remove` also deletes `/var/lib/swizzin/arr.json`.

## [sheergood-8] (Nov 28 2026)

### Added
- `panel-host-collect` also finds each user's qBittorrent Web UI port and autobrr address (plus an
  autobrr API key, but only one whose name contains "dashboard", "panel" or "swizzin") for the
  dashboard's Torrent racing card. Same safeguards as before: no symlinks, files must belong to
  that user, values strictly checked.
- **Crash alert**: if the panel crashes repeatedly and systemd stops restarting it,
  `swizzin-panel-alert.service` (OnFailure of panel.service) posts one message to the Discord
  webhook saved in the panel's alert settings. `box update` installs it on existing servers and now
  refreshes the collector right away.
- `panel_host_remove` also removes arr.json and the crash-alert units.

## [sheergood-7] (Nov 27 2026)

### Added
- Panel collectors feed the dashboard's new cards:
  - `panel-f2b-collect` also writes bans per address over the last 7 days (`ips_7d`, top 500) for
    "Bans by country".
  - `panel-host-collect` writes `/var/lib/swizzin/arr.json` (root:swizzin 0640): the local address
    and API key of Sonarr and Radarr for the dashboard's "Media queue". It reads each app's own
    config.xml (path from its systemd unit), refuses symlinks and files not owned by the app's
    user, and only accepts a plain API key, port and URL base. Removed when neither is installed.

## [sheergood-6] (Nov 27 2026)

### Security
- **The panel can no longer be used to become root.** Its sudo rule allowed `systemctl enable *`,
  and `systemctl enable` accepts a path to a unit file, so anyone who took over the panel process
  (user `swizzin`) could start a unit of their own as root. App control now goes through a small
  root-owned wrapper, `/etc/swizzin/scripts/panel-systemctl`, which accepts only start / stop /
  restart / enable / disable and a plain unit name (no paths, no options), and refuses ssh, systemd,
  networking, firewall and fail2ban units.
  - The new sudo rule (`panel_sudoers`) is written only once the installed panel uses the wrapper,
    and only after `visudo` accepts it, so app buttons and sudo itself can't break. `box update`
    and `box upgrade panel` apply it; older panels keep the old rule until they're updated.
- FORK.md / CI: the wrapper is shellchecked in fork CI.

## [sheergood-5] (Nov 27 2026)

### Changed
- **FileBrowser Quantum now signs in like the original File Browser**: open it from the dashboard and
  you get its own login page (no browser popup); sign in with your swizzin username and password. The
  dashboard and Quantum stay signed in independently, and logging out of Quantum takes you back to
  its login page without touching the dashboard. Sessions last a week.
- Why the earlier versions logged you out: the dashboard's login is saved by the browser and sent
  with every request to the site. Quantum answers "not signed in" with HTTP 401, and a 401 to a
  request carrying that saved login makes the browser forget it (reproduced in Chrome: one 401 from
  Quantum and the dashboard's next request is refused). nginx now passes those answers on as 403
  for browsers that carry the swizzin login, so the browser keeps it; everyone else still gets 401.
- **Run `box upgrade fbquantum`** to switch over (config version 4). Quantum starts with a fresh
  database with your swizzin login as its admin account; the previous database is kept as
  `fbquantum.db.before-v4`. Your files are not touched.

### Tests
- Replayed in a real Chrome: dashboard login → open Quantum (login page, no popup) → wrong password
  → log in → files → back to dashboard → Quantum still logged in → log out of Quantum → its login page;
  the dashboard stayed signed in at every step and no 401 reached the browser.
- CI (`test-fbquantum.sh`) now checks the password login, that a wrong password and a stray
  `X-Swizzin-User` header get nothing, and every file operation.

## [sheergood-4] (Nov 27 2026)

### Fixed
- **FileBrowser Quantum still showed a browser login popup and logged you out of the dashboard.**
  sheergood-3 still let nginx check the login itself (against `/etc/htpasswd.d/`), and Quantum's
  share pages still answered "who am I?" with 401. Either one makes the browser forget the saved
  swizzin login.
  - nginx now asks the **swizzin panel** (`auth_request` → `/auth/check`) whether you're signed in:
    exactly the check the dashboard makes, against the same password file. If you aren't, you're sent
    to the dashboard's sign-in page and straight back to Quantum afterwards: never a browser popup.
  - Quantum's share pages' 401 answers go out as 403, so opening a share link never signs you out.
  - Someone signed in as another swizzin user gets a short "Not your files" page instead of Quantum
    (it shows the main user's home folder).
  - The account Quantum creates for you now has share, API and full file permissions on your home
    folder (sheergood-3's could browse but not upload or share).
  - Falls back to plain nginx basic auth if the panel isn't installed or nginx lacks auth_request.
  - `box update` refreshes Quantum's nginx config whenever the panel is updated, and keeps the
    previous one if nginx rejects the new one.
- Config files carry a version (`# swizzin-fbquantum-config: 3`) so `box upgrade fbquantum` knows
  exactly what to migrate.

### Tests
- New CI job (`.github/scripts/test-fbquantum.sh`): runs the newest stable Quantum with swizzin's
  config and checks sign-on, admin + share permissions, browse, upload, overwrite, download, share,
  delete, socket permissions and that nothing listens on TCP.

## [sheergood-3] (Nov 27 2026)

### Fixed
- **FileBrowser Quantum logged you out of the dashboard and showed a browser login popup.** The
  dashboard keeps you signed in with the browser's saved swizzin login. Quantum checked its own login
  as well and answered "not signed in" (401) to requests that carried that saved login; browsers read
  that as "the saved password is wrong", threw it away, and so the dashboard logged out too and the
  popup appeared.
  - Quantum now uses **single sign-on**: nginx checks the swizzin login (the same one the dashboard
    uses, so no popup when you're signed in) and tells Quantum who you are. No second login, and no
    separate Quantum password to manage. Measured: a full browser session through the dashboard and
    Quantum produces zero 401 responses and the dashboard stays signed in.
  - Quantum now listens on a private unix socket (`/run/fbquantum/fbquantum.sock`, `0660`, group
    www-data) instead of a TCP port, so only nginx, the master user and root can reach it; other local
    users can't connect or pretend to be you. Share links (`/fbquantum/public/`) still work without
    signing in and can't carry the sign-on header.
  - **Existing installs: run `box upgrade fbquantum`.** It switches the setup over, starts Quantum with
    a fresh database (the old one is kept as `~/.config/fbquantum/fbquantum.db.before-sso`; your files
    are not touched), and restores everything automatically if the new setup doesn't start.

## [sheergood-2] (Nov 27 2026)

### New
- `swizzin-host.timer` (hourly + at boot, root): `scripts/panel-host-collect` writes memory module
  details from `dmidecode` to `/var/lib/swizzin/hostinfo.json` for the panel's server-specs popover,
  and copies Plex's local token to `/var/lib/swizzin/plex-token` (`root:swizzin 0640`, removed when
  Plex is uninstalled) for the "Now playing" card. Added by `box update`; removed with the panel.
- **FileBrowser Quantum** as a swizzin app: `box install fbquantum`, `box upgrade fbquantum`,
  `box remove fbquantum`. It's the maintained successor to File Browser (archived Aug 2026).
  - only ever installs `-stable` releases, checks the GitHub SHA-256 digest and that the binary runs
    before replacing anything; `box upgrade` keeps the old binary and database and rolls back
    automatically if the new version doesn't start
  - (superseded in sheergood-3 by single sign-on on a unix socket)
  - runs as the master user under a hardened systemd unit; the binary is root-owned in
    `/opt/fbquantum`; settings and database in `~/.config/fbquantum`
  - the account uses your swizzin username and password, which are never written to the config,
    the log or the process list
  - `box remove fbquantum` removes the app and its settings; your files are not touched
- weekly upstream sync (`.github/workflows/upstream-sync.yml`): merges new `swizzin/swizzin`
  commits into a test branch, runs the fork's full CI, and fast-forwards `master`/`custom` only if
  it passes; conflicts or failures open an issue and change nothing. See `FORK.md`.
- `fork-ci` now also checks file permissions and can be called by the sync job.

## [sheergood-1] (Nov 27 2026) — fork of 3.15.0

Changes in [sheergood/swizzin](https://github.com/sheergood/swizzin). **Every upstream application
and script is unchanged**; this fork only upgrades the panel and adds what it needs. See `FORK.md`.

### New
- panel: liquid-glass dashboard from [sheergood/swizzin_dashboard](https://github.com/sheergood/swizzin_dashboard) — CPU, GPU, drive health and wear, live network and disk I/O; the original UI stays at `/classic`
- panel: server time (12/24 h), public IPv4 and IPv6 with provider and location, and weather at the server or at your device
- panel: data transferred today, yesterday, this week, last 7 days, this month and all time, plus a 7-day chart and table (vnstat, which the panel now makes sure is enabled)
- panel: SSD/NVMe wear level with estimated remaining life; HDD SMART attribute table with last self-test
- panel: Security card with fail2ban status and recent bans
- panel: `swizzin-smart.timer` (root, every 10 min) runs `scripts/panel-smart-collect` → `/var/lib/swizzin/smart/`; never wakes sleeping HDDs; installs `smartmontools`
- panel: `swizzin-f2b.timer` (root, every 2 min) runs `scripts/panel-f2b-collect` → `/var/lib/swizzin/fail2ban.json`; read-only towards fail2ban

- panel: `panel-smart-collect` also reads SMART for disks behind hardware RAID controllers (MegaRAID/PERC, HP Smart Array, Adaptec, Areca, 3ware) found with `smartctl --scan-open`

### Production safety
- box update: the panel extras (SMART, fail2ban, vnstat setup) run isolated — a failure prints a warning instead of aborting `box update`
- panel upgrade: after restarting, the panel is health-checked (`/login` must answer within ~20 s, honouring `PORT`/`URLBASE`); if it doesn't, `/opt/swizzin` is rolled back to the previous commit automatically, keeping `core/custom`
- panel: switching an existing panel to the fork first saves `/root/swizzin-panel-backup-<date>.tar.gz`, and leaves the panel untouched if the fork can't be fetched
- CI (`.github/workflows/fork-ci.yml`): bash syntax for every script, ShellCheck errors on the fork's own files, Python collector compile, missing-helper check

### Changed
- setup: clones `sheergood/swizzin` (override with `SWIZ_REPO=...`)
- panel: installs and upgrades from `sheergood/swizzin_dashboard` (override with `PANEL_REPO` / `PANEL_BRANCH`); existing panels are switched to the fork on `box update`, keeping `core/custom`
- CI: the upstream `label-conflicts` workflow is removed — it only works on swizzin's own pull requests and always fails on a fork

### Fixes
- panel: all git commands on `/opt/swizzin` run as the `swizzin` user — as root, git refuses the repo ("dubious ownership"), which made `box update` silently skip switching the panel to the fork and disabled the rollback
- panel: upgrade workaround now removes `/opt/swizzin/core/custom.tmp` (the path was missing its leading `/`)

## [3.15.0] (Feb 12 2026)

### Removed
- @flying-sausages: Remove mango (#1263)
- @flying-sausages: remove: autodl (#1253)
- @brettpetch: delete(readarr): Retirement of readarr due to metadata issues. (#1241)

### New
- @s0up4200: feat: Netronome (#1244)
- @s0up4200: feat: qui (#1256)

### Fixes
- @s0up4200: fix: include netronome in user management scripts (#1257)
- @flying-sausages: fix: bad grep in calibreweb udpater (#1260)
- @flying-sausages: fix: calibre libxcb-cursor0 dependency (#1259)
- @the-mann: Fix Kobo Sync (#942)
- @brettpetch: bugfix(deluge): Ensure that python3-packaging is installed (#1271)

### DX
- @flying-sausages: formatting upgrade (#1248)
- @flying-sausages: Add shellcheck source comments (#1279)
- @flying-sausages: fix editorconfig shfmt support (#1278)


## [3.14.0]

## Aug 16, 2025

### New

- @brettpetch:    feat(nzbget): Add upgrade path to nzbget.com (#1222)
- @martylukyy:    feat(qbittorrent): add support for 5.1.x (#1226)
- @stickz:        rTorrent: Add support for 0.15.1 (#1207)
- @stickz:        rTorrent: Add support for v0.15.5 (#1239)
- @stickz:        rTorrent: Add 0.15.3 UDNS support (#1231)

### Fixed

- @brettpetch:    Sabnzbd: Fix base_url (#1225)
- @brettpetch:    fix(deluge): Deluge 2.2 Support (#1227)
- @brettpetch:    fix(utils): Increase RAM requirements for compiled (#1230)
- @brettpetch:    @pre-commit fix: sync client_body_buffer_size with main config (#1200)
- @daniel:        @pre-commit-fix syncthing apt url (#1197)
- @brettpetch:    hotfix(tautulli): Python 3.12 not supported (#1240)

## [3.13.0]

## Nov 15, 2024

### New:
- qBittorrent 5 support for Bookwork+ and Noble+ distributions
- rTorrent 0.10.0 support

### Removed:
- Buster support

### Fixed:
- deps: ensure cron is installed
- ruTorrent: v5 compatibility
- noble: box update bug
- sonarr: fix long interactive searches
- qBittorrent: Backport ssl validation fix to v4.6.7


## [3.12.0]

## June 22, 2024

### New:
- Ubuntu Noble support

### Fixed:
- Libtorrent will use boost 1.85 on bookworm and newer distros
- Libtorrent version string grep
- Install rsyslog explicitly for fail2ban
- qbittorrent: add qt6-base-private-dev depedency

## [3.11.1]

## March 12, 2024

### SECURITY:
 - Pyload has been removed from installation due to a Remote Code Execution vulnerability (CVE-2023-0297). Existing users will be encouraged to uninstall the software with every box update. This is a major issue, please remove. You've been warned!

### Fixed:
 - curl: scripts may use the wrong path (/usr/bin/curl) if curl has been previously primed during execution of the scripts and which caches its path. Clear the hash table for curl after we compile it ourselves to prevent odd errors.

## [3.11.0]

## Feb 17, 2024

### New:
- Sonarr v4 support :tada:

### Changed:
- nginx: stop version emission
- boost: more robust mirror fallback mechanisms
- curl: upgrade to 8.4
- box: package descriptions have been updated
- node: bump to 20.x LTS

### Fixed:
- rutorrent: country flags
- autobrr: issue with package selection during install
- navidrome: fails to download on arm64
- netdata: install/remove url
- nzbhydra: java variable resolution
- nzbhydra: use python wrapper for launching
- nzbhydra: upgrader issues
- rtorrent: build flag issues
- rtorrent: remove piece boundary fix
- rtorrent: pin xmlrpc to rev 3212
- fpm: fix dotenv dependency issue in focal/buster
- nginx: fancyindex installation (note, it should fix existing installs if you haven't touched anything)


## [3.10.0]

## November 6, 2023

## SECURITY

> [!WARNING]
> All btsync/rslsync users are encouraged to check their installations to ensure they have a Web UI password set. You can do so from the Settings > Web UI. This issue should be resolved moving forward. New installations should once more prompt username/password generation on first setup.

- btsync/rslsync: we were made aware that new installs of resilio haven't been prompting users to create passwords. To be clear, this is a regression, as previous behavior prompted the user to create a password on first setup. It was identified the the "Skip EULA" config option was causing this behavior and has been removed. An update script will run to remove this option from existing configs, but it may not trigger password creation.

### Changed:
- rtorrent: stickz commited a bunch of performance related patches. Enjoy!
- qbittorrent: builds for 4.6 have been enabled but not thoroughly tested. Feel free to report any issues

### Fixed
- qbittorrent: overzealous grep will continue to warn you of "misconfigurations" despite having the desired bind config set.
- npm: swapped from script to repo method of initializing npm and nodejs
- calibre-web: don't set proxy_bind (fixes issue with ipv6)

## [3.9.2]

## September 16, 2023

### Meta/Development:
- Update pre-commit.ci integrations
- Update contributing.md
- Remove feathub link from issue template

### Changed:
- nginx: dhparam generation will now happen asyncronously
- tautulli: now uses a venv, updated buster to use pyenv
- rtorrent: xmlrpc will now track super-stable
- rtorrent: added PGO build option

### Fixed:
- curl: regression with gcc12 on jammy
- curl: fix potential unzip issue
- qbit: expand qt6 deps (packages were split)
- qbit: fix deps for focal
- qbit: don't bind to `*` if nginx is installed. Warn existing users of this (mis)config
- arrs: allow access for /feed/calendar via nginx
- nginx: maintained update code
- nginx: fix package errors during remove
- pyload: fix pycurl install
- rtorrent: various fixes
- jfago: will no longer run as root

## [3.9.1]

## July 16, 2023

### Development:
- add pre-commit.ci integration

### Fixed:
- mango: stop offering to install mango on arm because it's unsupported
- updates: add echos to all update actions
- rtorrent: build shared libs for curl (should fix compile errors related to zlib)
- rtorrent: autoremove after repo clean (should fix segfaults related to xmlrpc-c)

## [3.9.0]

## June 26, 2023

### New:

- os: bookworm support
- os: use gcc-12 in Jammy

### Changed:

- deluge: compile flags are more optmized
- qbittorrent: use O3 compile flag

### Fixed:

- nzbhydra: broken variable
- mylar: urllib3 pip depends
- curl: use cmake
- curl: don't use curl to install curl
- rtorrent: udns can't use ipv6

## [3.8.0]

## May 4, 2023

### New:

- rtorrent: add UDNS install option
- rtorrent: compile a fancier, featureful version of curl

### Changed:

- rutorrent: enable localhostedmode (will load much faster now!)
- autodl: change some downloading logic
- rutorrent: install ffmpeg by default
- rutorrent: update config for v4.1.4

### Fixed:

- let's encrypt: respects ecc certs for hooks
- sabnzbd: python packaging logic for v4 (python3 < 3.8)
- bazarr: python packing logic improvements and remove EOL support (python3 < 3.8)
- rtorrent: limit piece preloading to torrents uploading at 50KB/s+ (no updater script for this. [It's a simple config change if you want this](https://github.com/swizzin/swizzin/commit/cd3519824a8b7dc631d2d709533024533c87aac8))
- nginx: remove duplicate packages from install params
- rutorrent: arm64 support for filemanager (reinstall the plugin if this is you)

## [3.7.1]

## April 15, 2023

### Updated
- rutorrent: version 4.0.2, 4.0.3 compatibility

### Fixed
- rtorrent:
  - resolve lockfile crash
  - patch xmlrpc-c for newer architectures
  - support 10gbit throttles
  - lower repo priority on the installation options
- nextcloud: version pinned everything except jammy
- lounge: remove problematic `npm config set`

## [3.7.0]

## April 2, 2023

This release is mainly aimed at improving the ruTorrent issues as a result of a recent surge in development, but a few other improvements made it in as well.

### New
- New application: jfa-go

### Changed
- qbittorrent: disabled 4.5 branch on buster due to gcc incompatibilities
- rtorrent: compiliation improvements and better LTO settings thanks to @stickz
- rtorrent: installation speed improvements thanks to @stickz
- php: will now set path in the pool config, avoiding the need to manually set path in ruTorrent configs
- readme: removed more feathub links

### Fixed
- rtx: revert to filemanager pinning on 4.0 rutorrent version
- rtx: better tag detection of your current installation
- rtx: ensure rutorrent directory is a git safe.dir
- rutorrent: better version matching, avoid beta releases now that 4.0 is stable
- rutorrent: botched scgi creation
- quota: fix rutorrent diskspace creation (use existing function rather than duplicate code)
- wireguard: finally found the pesky bug causing rt kernel to be installed in buster (should be generally more functional in buster now as well)
- box list: not showing package names

## [3.6.0]

## January 21, 2023

### Changed
 - Do not use git.io links for quick setup. Bespoke s5n.sh links have been setup for this
 - Stretch and Bionic have officially been EOL'd. The current commit will be retagged for eol-bionic and eol-stretch. Please update your OS to something that isn't 5+ years old
 - rtx now supports some rudimentary cli options for installing plugins and themes without the GUI
 - qBittorrent now supports version 4.5
 - Deluge 2.1 is supported
 - Node version has been bumped to version 18 LTS

### Fixed
 - qBittorrent now has some better error handling
 - Deluge Automat version has been pinned


## [3.5.3]

## October 15, 2022

### Changed
 - qbittorrent: installs now default to RC_1_2 libtorrent branch for 4.4.x (following upstream). You may choose to compile with RC_2_0 if you `export LIBTORRENT_VERSION=RC_2_0` before install.
 - panel: added proper log management/levels


### Fixed
 - fpm: fixed installation on stretch, bionic and buster
 - netdata: uninstall now exists (again)
 - mango: fixed dl links
 - calibre: libopengl0
 - nginx/php: add zip module
 - rutorrent: fix version sorting, install latest
 - rtx: fix version grepping for tag support in many plugins
 - rutorrent: un-pin filemanager plugin
 - deluge: don't chmod deluge.UpdateTracker.py
 - qbit: removed useless code
 - panel: fixed log spam of missing profiles (nginx, vsftp, quota, rclone, ffmpeg, etc)

## [3.5.2]

## September 2, 2022

### New
 - rtorrent: add user patch support

### Fixed

 - transmission: add support for nginx fancy index download endpoint
 - jellyfin: support new install settings/locations
 - wireguard: postdown script was adding the nat rule instead of deleting it

## [3.5.1]

## July 10, 2022

### Fixed
 - x2go: debian keychain quirk
 - prevent log clobbering from certain commands
 - rtx: DarkBetter and MaterialDesign themes are ruTorrent submodules now
 - jellyfin: fix apt dependency resolution

## [3.5.0]

### New
 - Ubuntu Jammy Support (22.04)
 - Add b to funding. Toss him some money.

### Updated
 - The Lounge will now use yarn for the install method. Existing installs will be swapped to the new method.
 - ruTorrent installs will no longer install club-quickbox theme by default. The theme needs work to be compatible with v4

### Fixed
 - Pull git repo updates as user owning repo (Ubuntu CVE fix)
 - Update the *arr nginx configs
 - apt-key is deprecated, use current best practices for pulling in keys
    - Existing keys won't be updated. You will only start to see noisy warnings starting in Jammy, so this will only potentially affect you if you dist-upgrade, but keys previously via apt-key will still work
 - hold rtorrent/qbittorrent packages when compiled
 - wireguard wasn't installing iptables even though it depends on it
 - emby upgrader qol fixes and suspiciously missing arm support
 - qbittorrent 4.4.3.1 update broke version matching because it was fuzzy, now it is not.

### Upstream issues
 - Jellyfin builds are known not to work under Jammy. This is not our fault. Track here for info on when this is resolved.
    - https://github.com/jellyfin/jellyfin/issues/7742

## [3.4.0]

### New
 - Readarr has finally left beta

### Fixed
 - rtorrent: optimize performance (thanks stickz!)
 - qbittorrent: fix git tagging for qttools compiles
 - bazarr: fix proxy setup bad sed

## [3.3.2]

## Feb 18, 2022

Hotfix release

### Fixed
 - radarr: properly setting host variable in the reverse proxy (todo: lidarr, etc)
 - flood: fixed an issue which was causing an unresolvable issue during `box update`
 - sabnzbd: bump pyenv version requirements
 - rutorrent(filemanager): pinned filemanager-share/media packages to match fm

## [3.3.1]

## Feb 13, 2022

Hotfix release

### Fixed
 - grep in check_installed function will now make a more reliable check. It was sometimes greedily matching the string "not-installed" causing apt_install to skip the package.
 - Pinned filemanager-rutorrent to last known working commit as the latest commit is broken and causing ruTorrent to not load.
 - Mango pushed another config change which caused the app to break.

## [3.3.0]

## Feb 12, 2022

Some good fixes in this release that have been some glaring issues for a little while now. Major improvements to the ruTorrent install-flow, enabling qbit 4.4 builds and fixing broken flood compiles.

Also, lots of first time contributors in this release. Thank you for your contributions!

### Updated
 - qBittorrent
   - qBittorrent now has support for version 4.4.*
     - These builds utilize libtorrent 2.0 and QT6
     - Thanks to @userdocs and their contributions to providing us a github workflow to produce the deb builds used in the new version for cmake/qt6 automagically
   - qBittorrent reverse proxy will now properly write the cookie path
 - ruTorrent
   - ruTorrent will now pin to the latest version tag on install. Master has become a bit unstable so this should provide a better experience for everybody. swizzin has generated some logic to keep installs rolling with the most recent tag.
   - `rtx` is now version aware when you install plugins will do its best to install a plugin from a matching version tag
   - pulled the autodl-plugin into our organization and applied the patches to make it work with ruTorrent 4
   - If you are still having version issues and plugin problems, please uninstall and reinstall ruTorrent -- we don't officially support upgrades, so a reinstallation would be the best way to resolve outstanding issues at this point. Be aware some settings/traffic data may be lost. I would encourage you to backup your ruTorrent folder (/srv/rutorrent) first if you value this data and would like to attempt to restore it.
 - rTorrent
   - Community members have provided patches to help fix some instabilities to rTorrent:
     - bencode dos vulnerabilities in rTorrent 0.9.6 (@static53)
     - fix a crash in rTorrent when xmlrpc receives invalid data (@stickz)
   - rTorrent has internally received some TLC and code updates as the rtorrent code is some of the first that was ever contributed to this repo
 - Flood
   - We now use jesec's fork and npm install this package globally. Existing users of flood will need to reinstall their package to receive updates moving forward. We no longer compile flood on a per-user basis. Regretfully some double authentication issues remain; however, I determined this to be the best solution since we have support for all the backends flood supports. If you take issue with the new layout, see the reasoning [here](https://github.com/swizzin/swizzin/pull/579#issuecomment-1030685911)
 - mango
   - updated the default config and push new config on mango upgrades (@rubysamurai)
 - mylar
   - cleaned up some issues preventing a clean experience on a fresh installation
 - `box`
   - The box management script has received some TLC in the form of refactoring
   - `apt_install` function will now do some checks and only inform you about the packages it is actually installing

### Internal/Development notes
 - New function `github_latest_version` in the utils functions
   - `github_latest_version mylar3/mylar3` queries the release page of the org/project and returns the latest version of a package. You can then use this version to generate your case statement to download stuff based on architecture.
 - Restructured patches to live in `sources/patches/appname`


## [3.2.0]

## January 1, 2022

Happy new year! Due to some recent, major bugs, swizzin is getting an update today to fix some issues with AutoDL and Deluge 1.3. Also a few new apps and some other fixes.

Enjoy!

### Added
 - Navidrome
 - Mylar
 - Debug functions

### Updated
  - Node to 16 LTS

### Fixed
 - Some bazarr variables were returning as null and creating chatter
 - Incorrect python version being used during `box chpasswd` with Deluge 1.3 installed
 - Branch used when installing 1.3-stable of Deluge
 - Calibre-web installer to update venv requirements on upgrade and remove the deprecated `-f` flag
 - Pinned ruTorrent to a known working commit to prevent a fatal error with outdated autodl
 - Nextcloud broke download links for older versions

## [3.1.1]

## October 14, 2021

### Added
 - `populate_var` function for swizdb toolkit

### Updated
 - Node version bump to 14 LTS.
   - We will no longer clobber your choices if you are running a newer node version than is required by swizzin packages

### Fixed
 - apt function `check_install` was sometimes improperly returning the installed status of dependencies

## [3.1.0]

## September 20, 2021

### Added
 - New app: Autobrr
   - A torrent client agnostic replacement for Autodl-irssi written in go.
   - Still in active development. The author was kind enough to contribute the entire flow to swizzin, which is why it has been included despite being in active development.
   - Consider not using it quite yet if you are afraid of potentially having to reinstall the application and reset-up your filters in the event an app upgrade requires a full database wipe. That said, the application currently does what it says on the box.
 - Checking out the `develop` branch will keep you on `develop` over future runs of `box update`

### Updated
 - Sonarr installations will now use the tarball method of install rather than the apt repo (fixes Bullseye "no repo found" for Sonarr)
 - Include arm64 in official support during install
 - nginx will now default to TLS1.3 and http/2 connections
 - made tests a bit less noisy
 - Offer to remove mysql database when removing nextcloud

### Fixed
 - Autodl grepping for gui/server ports could accidentally return the wrong port if your client was fully setup.
 - `/home/${user}/.config` will now be generated when creating/adding a user to prevent scenarios in which `~/.config` is created and owned by `root`
 - Parsing `--test` and `--env` arguments during setup
 - enable pre-allocation in qbittorrent by default (XFS users rejoice)
 - Calibre: `os_arch` command not found during upgrade
 - Filebrowser arm compatibility was broken on upgrades

## [3.0.0] was technically months ago edition

## August 16, 2021

### Added
 - develop branch
 - Styled echos (@flying-sausages)
   - We are working to make the installers more quiet and streamlined. If you notice anything odd or out of place, feel free to bring it up!
 - ARMv64 support
 - Radarr v3 (dotnet)
   - #diemono
 - Prowlarr (@bakerboy448)
 - Ombi v4 -- ombi v3 is no more
 - Airsonic (@flying-sausages)
 - Calibre, Content server and Calibre-web (@flying-sausages)
 - `sources/globals.sh` loads the most commonly used functions. Useful for writing your own scripts or debugging swizzin or reasons
 - Actually upgrade plex if you run `box upgrade plex` after the install installation of the update script
 - `box upgrade lounge`
 - `touch /etc/swizzin/.dev.lock` to prevent `box update` from forcing you to git head. Useful for troubleshooting or saying "stop updating my swizz"
 - Reboot required detection at the end of `setup.sh`
 - Unattended setup. Please see related docs for info on how to use (accepts arguments and env files)
 - cracklib is now mandatory when choosing an account password, unless you can read the docs
   - Please make sure you elevate to root properly `su -` is the correct command, not `su`. A note has been added to the readme.
 - Echo ports at the end of installers if nginx is not installed
 - bash completion (@userdocs)
 - `swizdb`: functions for a persistent storage of swizzin application-related config options
 - `box test` (mostly for dev QoL)

### Removed
 - Xenial support (stretch life support notice ~ June 2022)
   - Last commit supporting xenial lives at tag: xenial-eol. Please consider upgrading your server!
 - Sonarr v2 (old stable)
 - Couchpotato
 - Headphones
 - Subsonic
 - Revert: Add Komga -- it's probably not coming back

### Updated
 - Libtorrent static libraries: any version of qBittorrent can be installed with any version of Deluge.
   - Deluge and qBittorrent now use static libraries built directly into the apps themselves. This allows them to be version agnostic which will be important for retaining compatibility with upcoming qBittorrent versions while maintaining compatibility with the slower pace of Deluge development.
   - Libtorrent will accept a patch at `/root/libtorrent-${libtorrent_branch}.patch` if you would like to change the settings of libtorrent before compilation
      - During upgrades Deluge and qBittorrent will ask to continue to use the existing version of libtorrent if it deems the current version acceptable for the requested change
   - Bullseye will likely be the last OS supporting Deluge 1.3.15 as steps will not be taken to maintain python2 compatibility if/when distros purge python2 packages
 - Jellyfin: Use apt-get to install the jellyfin packages from the officially maintained repositories
 - Quick start: Made the quick-start command shorter and more memorable. Added the `source` to help prevent `box` post-install confusion.
 - Librespeed: update nginx config
 - Refined global depends (added things like `jq`)
 - Some usernames cannot be used when adding a user
 - pip2 is install from getpip if using bullseye or focal
 - Websocket support for Mango
 - rar/unrar install function
 - update sabnzbd:
   - Support 3.2.0
   - Update python version requirements
   - Pre-write config template to prevent infinite `sleep`
 - Update backports management
 - Pin nextcloud to v20 on Bionic
 - Code quality cleanups
 - Allow subdirectories in `/etc/nginx/apps`
 - Removed ungraceful ExecStop command for `deluged`
 - \*arr scripts are becoming more uniform
 - Ensure swizzin directory perms stay correct between updates
 - Moved to opt:
   - Lounge
   - sabnzbd
 - Add config purging to ombi
 - Use upstream removal script for netdata
 - Add equivalent of apt-get install --only-upgrade to `apt_install`
 - Moved unzip to global depends

### Fixed
 - qBittorrent depends were getting a bit too heavy. All deps are installed without use of recommends for qBittorrent and qt-related libraries.
   - ***FOCAL ERRATA:*** By default, focal recommended to install an entire x server, mesa, gnome3 and a display manager, gdm, simply for requesting two qt development packages. If you find your server "crashing" or stop responding, it's probably suspending due to power management provided by `gdm`. Gnome 3 is an entire desktop package and the entire x11 server along with gnome3 and gdm can be safely purged if you run a headless server. If you installed gnome or a gui on purpose, you know who you are.
   - It does not appear Debian has ever had this issue.
 - Fixed an issue with nginx + remote torrent adder extension & php
 - Lots of bug fixes all throughout qbit and deluge scripts during rewrite
 - Refine panel (`swizzin`) user permissions and abilities
 - Circumstances in which transmission did not install nginx proxy (all of them)
 - Cat and mouse with python2/pip2 and focal
 - `box upgrade curl` broke a couple times but we fixed it (it's been a long time since we posted a changelog...)
 - jellyfin:
   - cache and metadata paths
   - nginx proxy ip
 - fixed an issue with pyload and setuptools>45 (aka python3 only setuptools)
 - qBittorrent: made the systemd service more graceful
 - Emby and JF cannot be installed side by side, so you will be prevented of this scenario.
 - organizr v21 fixes
 - various pyenv fixes
 - fixed ~/.config permissions to ensure the user always owns this
 - fpm compilation in focal
 - typo in jackett updater script that was causing it to fire unconditionally
 - stretch-related pip maintenance
 - typos in various echos
 - Hotfix jellyfin baseurl and bind ip settings during setup
 - Basic auth was protecting emby for some reason
 - Ensure sonarr is using the correct branch when running its nginx config
 - Fix sonarr timeout when waiting for heartbeat
 - boost mirror died, updated main and added a backup
 - rtorrent mirror died
   - recreated approximate patch-set of the tarball shipped from rtorrent.net for 0.9.6 and patched rtorrent for bullseye
 - ruTorrent: Ensure /srv is created, get rid of cds, remove cloudscraper and python dep
 - Don't spam syslogs with trasmission chatter
 - python2 virtualenv installation of focal/bullseye
 - ensure users can read their own wireguard configs
 - set Let's Encrypt as the default certificate authority (acme.sh now defaults to zerossl)
 - fixed bazarr config for sonarrv3
 - Fixed a few erroneous paths in lounge scripts
 - Fixed a scenario which would cause `box upgrade sabnzbd` to fail
 - bad service name in resilio sync updater
 - kill `box chpasswd` if user does not exist
 - bazarr deployment method has been moved to github releases due to compiled translations

### GitHub Meta
 - Updated issue template that we hope is easier to fill out
 - No longer auto closing issues

### Developer Meta
 - PR Template
 - Use conventional commits to explain changes
 - Utilize CI to make PRs easier
 - Contributing guidelines updated
 - Code is linted for formatting
   - We format with spaces. I can't help if spaces make you feel some kinda way.
 - Editorconfig and workspace preferences for development
 - vscode snippets to make life easier for repetitive functions
 - Recommended extensions to ensure your code is formatted properly

## [2.6.0]

## October 8, 2020

### Added
- Sonarr v3. Rejoice!
- A couple new global depends (`box update` to get these)
- `apt_install` now accepts `--no-recommends` as a parameter

### Fixed
- qBittorrent was going a little *too* happy when installing depends. qBit will not install recommended pacakges anymore when building.
  - For folks running qbit already, three packages were identified as starting unnecessary services. The following packages are safe to stop their services and/or remove them as well if you had them installed through the qBit build pipeline. ***PLEASE DOUBLE CHECK THESE YOURSELF AND IF IN DOUBT DISABLE SERVICES BEFORE REMOVING THEM!!!!***
    - avahi-daemon (Bonjour, aka, LAN Device Discovery)
    - wpasupplicant (Used for configuring wifi access points)
    - modemmanager (Used for configuring modems)
- Fixed qBit password changing with `chpasswd`
- Fixed force reannounce in the libtorrent 1.2 python binding
- Transmission was improperly setting RPC port when adding multiple users
- Fixed transmission watch directory creation
- Wireguard will now output some debug info in the event of a `modprobe` failure
- Ported python helper scripts to python3
- Jackett complete removal
- Specify `python2.7` as `python` and `python2` are not guaranteed to work under Ubuntu Focal Fossa
- Usernames identified as causing conflicts have been blocked during setup. (i.e. `swizzin` and `admin`)

## [2.5.1]

## September 25, 2020

This is a maintenance release for bugs discovered within the past few days

### Fixed
- Added a check for whether or not the new `apt_install` function is correctly sourced during updates. The updater will prompt you to restart if needed.
  - This is because apt functions are now sourced in `box` rather than individual scripts. When running the update for the first time, box is using the outdated version which doesn't source `apt`. `apt` is correctly sourced on the next run.
- Ensure Deluge and qBittorrent have nginx upstreams configured correctly when adding a new user. Deluge was a regression, qBittorrent was an oversight
- Apt keys are now appropriately imported when installing x2go (apt function regression)
- Removed `--skip-update` flag from apt function (it was made redundant)
- Fixed the `skip_libtorrent_rasterbar` function for Deluge 1.3.* users
- Various update script fixes and improvements (less apt spam, less random app restarts)
- ruTorrent installer has been restructured to do less work when adding a new user
- Wireguard fixes and improvements:
  - Buster will now use backports. Stretch still uses unstable with adjusted pin priority.
  - Improved default interface recognition
  - Fixed non-default interface selection showing only one interface
  - Install wireguard with recommended packages to ensure kernel headers are also installed (required for dkms builds)
- rclone will now use `--allow-other` by default
- rclone removal is now a bit more complete (will leave rclone config though)

## [2.5.0]

## September 22, 2020

Lots has happened in the past few months, thus the relatively arbitrary 4 minor version jump.

As a point of business, both myself and flying-sausage are now accepting donations for the project through github sponsors. Please do consider donating to either of us as your contributions help us stay motivated to keep bringing you new features and work on maintaining the project.

[liaralabs](https://github.com/sponsors/liaralabs)
[flying-sausages](https://github.com/sponsors/flying-sausages)

### Meta (Repo) Changes
- [Discussions](https://github.com/liaralabs/swizzin/discussions) have been enabled! Please use this area instead of Issues for general project related chat and help. Otherwise, we can be found in Discord
- Issue links have been reworked to prevent folks from opening tickets without the bug report template
- Issues will be automatically closed if they are stale or do not follow the template.
- README badges. Fancy!
- Codefactor and Codacy support to help keep our repository well-coded.
- flying-sausages has been hard at work to bring you things like the [Contributing Guidelines](https://github.com/liaralabs/swizzin/blob/master/CONTRIBUTING.md). If you are interesting in creating a pull request, please make sure you read these so your work is in line with the rest of the repository

### Added
- Transmission
- Webmin
- qBittorrent
- Organizr
- Mango
- DuckDNS
- Libtorrent will now run some checks to see if you can skip compiling libtorrent when upgrading/installing Deluge or qBittorrent. You can force a skip of the libtorrent compile by using `export SKIP_LT=True` before running a script which calls the libtorrent functions (Deluge/qBittorrent)
- Libtorrent can be patched during compile (e.g. settings pack). Just make sure the file `/root/libtorrent.patch` is present and it will be applied during libtorrent compiles.
- NZBHydra2 and an automated migration assistant. (`box upgrade nzbhydra`)
- Many new functions have been added for utility and apt purposes. This only concerns folks who intend to write contributions to the project. Mostly `apt` and `utils`


### Updated
- SABnzbd now has an upgrade script and will install `sabyenc` with pip
- Python applications have been moved from home directories to `/opt`. The majority of python packages now rely on virtual environments so that their packaging does not affect your system. Virtual environments are typically found at `/opt/.venv`.
- `setdisk` (the quota setting tool) has been rewritten
- `box` won't keep changing permissions on the swizzin repo now, so `box update` will be quieter
- `letsencrypt` will now run some checks for supported tlds when using the CloudFlare option
- `letsnecrypt` will not automatically stop/start nginx when certs are issued in standalone mode (i.e. not the default domain)
- Setup now is a bit more explicit about master user creation, whiptail dialogs are a bit bigger
- vsftpd and ZNC let's encrypt hooks are now smarter and more resilient
- Tautulli now uses Python3
- SickChill now uses Python3
- Wireguard is now multi-user friendly
- XMLRPC has been pinned to a stable version for rTorrent stability
- Filebrowser now has an upgrade mechanism. `box upgrade filebrowser`
- setup will error and quit if for any reason the initial adduser or password creation fails
- rclone install script is now actually useful
- ZNC PPA for Focal

### Removed
- Changes to `/etc/skel` have been removed. Your skel is safe now.
- NZBHydra 1 has been deprecated.

### Fixed
- Link the fancyindex module directly if it doesn't exist in the nginx directory
- Fix bazarr working directory on updates
- Ensure Deluge-web files are removed with Deluge
- Python2 virtualenv functions on Focal
- Don't attempt to downoad mono 5.18 on Focal (new version in focal repos)
- php restart uses the detected version rather than whatever was defined in your nginx conf
- irssi/autodl was not properly being destroyed if a user was deleted
- Remove screen-related directories when removing a user
- deluge-web.lock is now properly created during install
- rTorrent logging during upgrade actions
- SABnzbd 3.0.* is incompatible with feedparser 6.0.0
- Quassel core installs on Buster
- Ensure held packages are changed if we want to make changes to them
- Deluge install would mess up permissions on the `~/torrents` directory if the installer created that directory.
- Deluge install now adds users to the `www-data` group which fixes web access if rTorrent wasn't installed.
- Jellyfin repo location was changed
- Bazarr pip install was causing issues
- Lidarr now installs libchromafp
- vsftpd didn't have a remove script
- Bazarr logging would clobber the log file
- An issue with the order of operations in x2go install

## [2.1.0]

## April 28, 2020

This is a **massive** release! Over 100 files have been touched and updated with new standards and new ways of handling things like python packages. Special thanks to [@flying-sausages](https://github.com/flying-sausages) for all their help in getting this release ready and offering help with code review.

### Added
- Support for Ubuntu 20.04. This includes marginal python2 support and support for Deluge 1.3.15. Please be advised this may be the last LTS release which supports 1.3.15.
- Jellyfin media server ([@userdocs](https://github.com/userdocs))
- Librespeed speedtest page for your server ([@hwcltjn](https://github.com/hwcltjn))
- New functions for python2 virtual environments, PHP version management ([@flying-sausages](https://github.com/flying-sausages)) and a general place for repeated utils.
- pyenv has been added to add support for python versions which aren't natively supported by the OS
- pyLoad will now automatically configure itself, removing the need for user setup
- `box upgrade curl` will compile the latest version of curl on your server to help combat the curl bug present in Debian Buster.
- sabnzbd now has an upgrade script: `box upgrade sabnzbd`

### Updated
- Most python applications will now utilize a virtual environment in the master user's home directory
- Applications which support Python3 have been upgraded to use it.
- `service` commands have been removed in favour of `systemctl` to create a standard of service management
- `nginx-extras` will no longer be installed. `nginx-full` + the fancy index modules is enough and requires less packages (`extras` modules that are unused were causing new bugs in focal)

### Removed
- Support for Debian Jessie has been officially removed
- The CSF package has been removed. You may still remove the package with `box remove csf` but you can no longer install it.
- python-pip is not a global depend and has been removed from the initial setup

### Fixed
- Version 3.7.7 was accidentally hard-coded into the pyenv virtualenv function
- Lounge lockfile was incorrectly named
- `setfacl` was incorrectly called as `setacl`
- Update scripts should not start services if they were left in a disabled/stopped state
- An issue in the panel update script was resetting custom profiles, this has been fixed.
- `box update` now updates the panel again

## [2.0.0]

### March 30,2020

### Added
- swizzin no longer uses the quickbox_dashboard for system and service information. Introducing a new in-house panel for swizzin by swizzin with <3.

### Updated
- bazarr will now use python3

### Removed
- quickbox_dashboard has been permanently removed.

### Fixed
- GitHub API changed the output of some of their commands. Autodl was having some issues as a result, but the API change has been worked around.
- Some services which were stopped by the user were restarted erroneously during `box update`
- Deluge 1.3 installs will no longer utilize the `-dev` tag
- Ensure rapidleech sets group permissions for www-data
- Ensure rapidleech nginx conf is actually removed
- SickGear had some install issues
- Libtorrent lock was not properly detected in deluge installation


## [1.7.0]

### February 3, 2020

### Added
- xmr-stak has been deprecated and xmrig has been added in its place. The next time you run `box update`, the script will force an upgrade as long as the `/install/.xmr-stak.lock` continues to exist

### Fixed
- acme.sh (the let's encrypt backend) recently added some checks which could make using the let's encrypt script impossible if calling it by sudo. All acme.sh commands are now "forced" to bypass this.
- Some users have connection issues with certain clients, over SSL. This change should help fix that.
- Fixed a permission issue on new Jackett installations that was causing configuration parameters to not be saved and persist across restarts.
- Removed duplicate proxy headers for Jackett nginx config
- Fixed an issue with jackett failing to automatically update properly.
- Tautulli's internal updater was broken, it is now fixed.
- Update nextcloud nginx configuration for CVE-2019-11043
- Radarr permissions on `~/.config/Radarr` were a bit too permissive.
- Ensure user belongs to emby group.
- A few uninstall packages were leaving crumbs.
- Various `quota` package issues (#239)
- Bazarr package was slightly (mostly) broken
- Mono update logic
- Plex claim token wasn't quite claiming properly

### Changed
- ZNC will search for a backports/PPA version before using the main repo.
- Panel `sudo` commands will no longer log output to `/var/log/auth.log`
- Added the AdoptOpenJDK repo to ensure buster supports Java 8 for subsonic.
- Emby scripts will utilize github for all actions now

## [1.6.0]

### September 2, 2019

### Added

- Support for Deluge v2 for all OS except Debian Jessie
- "Repo" install option for rTorrent
- Option to claim plex server during installation

### Changed

- Nodejs will now install version 10 LTS

### Fixed

- Sonarr apt repo signing key
- npm installation

## [1.5.1]

### August 2, 2019

### Changed
- Refactored code to remove useless cats
- Disable automatic updates for Jackett due to broken updater (for now)

### Fixed
- Changed SSL function password name to prevent variable clobbering on first setups
- Disable lightdm to prevent circumstances where servers might suspend after installing x2go

## [1.5.0]

### July 23, 2019

### Added

- Documentation :boom: Please visit https://swizzin.ltd/docs. The wiki has been deprecated. Pull requests on the docs are welcome at https://github.com/liaralabs/docs.swizzin.ltd. Merge requests will automatically rebuild.
- Support for Debian 10 (may still be bugs)
- Support for PHP7.3
- Bug report templates. Please use these for creating descriptive bug reports the first time, every time.
- Spanish language support for panel

#### Package Additions:

- Filebrowser 2 (thanks to userdocs)
- Bazarr
- Lidarr
- rTorrent 0.9.8 enabled

### Changed

- Many long-winded and re-used functions have been branched to separate function files for ease of future updates. Update the code in one place rather than 3. (eg. mono, rtorrent, deluge)
- Debian 10 did not ship with checkinstall, thus a new package mangaement application has been pulled in: `fpm`
- Split libtorrent compile function from deluge to prep further applications requiring libtorrent.
- Migrated jackett to non-mono version.
  - Beware, known issue: https://github.com/Jackett/Jackett/issues/5208
- Update `ip` variable for `iproute2` version 5 compatibility (for use with xanmod custom kernels)
- Update mono snapshot to 5.18. Less memory leaks! :tada:
- Nextcloud version support has been limited to v15 for operating systems which will not upgrade beyond PHP7.0, as nextcloud has dropped support for 7.0 in its latest versions.
- SickRage is now SickChill
- Update sabnzbd to stable branch (khnielsen)
- Update ruTorrent script for new plugin depends
- rTorrent builds other than feature-bind have been re-enabled for all supported operating systems due to instability in `feature-bind`
- Lounge script has been updated for v3 features
- Plexpy is now Tautulli (I still can't spell that)

### Fixed

- Permissions on the `/etc/nginx/ssl` directory were global readable. This has been resolved.
- Longstanding typo in Jessie for adding the dotdeb php repo key
- Stuck jackett install :tada:
- Added checks to `box adduser` and `box deluser` to prevent clobbering and potential data loss issues.
- Removing flood will no longer remove ruTorrent (oops!)
- xmr-stak build script for new PoW algorithms
- systemd nofiles limit was too low
- Emby install location
- GPG key add for x2go on Debian
- sabnzbd dependency issues during install
- Stray exit 0 in update scripts was causing the update process to terminate early.

## [1.4.0]

### November 15, 2018

### Added

- Wireguard VPN package. Rejoice!
- VSFTPD and ZNC will now use your Let's Encrypt certificate. (d2dyno)

### Changed

- Simplified the rclone install script. (d2dyno)
- Plexpy is not Tautulli. (ooohhh)
- deluge-console will now be installed if choosing a "repo" install. (quarreldazzle)
- Ubuntu installer will now enable universe/multiverse repos
- xmlrpc now uses the advanced version to fix message flooding in the rtorrent gui (kennydeckers)
- Mono will use snapshot v5.8 to prevent issues arising from new versions (\#fuckmono)


### Fixed

- Fixed xmr-stak to use the new Monero PoW algorithm
- Radarr archive names changed slightly, fixed to ensure they still unarchive proper
- Fixed Ombi not starting
- Libtorrent sometimes failed to create a .deb file during compile (quarreldazzle)
- Emby URL structures to prevent install errors (kennydeckers)
- Jackett issues due to their new webserver implementation
- quota.lock wasn't created during install sometimes
- Make /opt if not existing
- `box deluser` will forcefully kill processes of users who are being deleted
- Headphones reverse proxy

### Removed

- clean_log function was useless

## [1.3.0]

### April 27, 2018

### Added

- Support for Ubuntu 18.04 (Bionic Beaver). Compatibility has not been thoroughly tested; however popular apps (rtorrent, nginx, deluge, mono-based, sickrage, etc) have been tested and should be working. Please report any issue you may have.
- Upgrades from 16.04 to 18.04 should in theory be possible. The biggest change at this time is the transfer to php7.2 from php7.0. The update script accounts for this, but it might not be perfect!

### Removed

- Support for EOL Ubuntu 17.04.

### Changed

- Mono will now utilize the 4.8.1 snapshot for all mono-based applications. This will hopefully prevent breakage due to bleeding edge mono updates and reduce frequency of updates. It became clear that there were some issues in general with Debian Jessie and these compatiblity issues should now be fixed as well.
- RPC mount (/{username}) will now be configured for Flood as well, even if ruTorrent is not installed (Compatibility for Sonarr/Radarr)
- Updated the xmr-stak script to account for the PoW changes from the recent hard fork.
- Added env_keep home for Ubuntu installs to negate the need to use `sudo -H` to reset your home folder to root every time.
- swizzin custom path reverted back to being set in .bashrc as .profile was causing issues for the majority
- btsync now runs as master user to prevent permission issues

### Fixed

- Only run ruTorrent plugin initialization on first install
- Ombi install/upgrade issues (upgrade to v3 should be soon)
- Update headphones PID path to prevent permission errors after reboot
- Emby repository issues under Ubuntu
- Removed some unneeded commands in rTorrent that might throw (ignorable) errors
- Panel update script should now respect your diskspace widget settings (home or root)
- Panel update script should now respect your custom.menu.php
- Small issue with the shellinabox systemd script
- Ensure ruTorrent plugins are properly initialized during rtorrent start
- Cleaned up a few straggling files that might've been left behind when deleting a user
- Fixed an issue where deluge configs for nginx weren't being generated for sub-users
- Fix an issue where php files in rtorrent/deluge download folders were being returned as a 404 -- this fix allows them to be served directly as downloads (php will not be executed in these folders as it is a security issue)

## [1.2.0]

### March 3rd 2018

### Added

- `rtx` or `box rtx` command for ruTorrent extras management like themes and plugins. The interface should feel similar to the installer/traditional box interface as it basically reuses the same code ;) Also added a few new plugins not currently included (fileshare, pausewebui, etc) that can be installed post-setup.

### Changed

- rTorrent will now use unix sockets rather than TCP sockets. While the TCP implementation was secured properly to prevent external access, there was still an issue of trust for local users (any user could access a TCP socket and execute arbitrary commands). This allows a finer grain of control for permissions and is ultimately the more secure/better way to implement the RPC layer.
- Some under the hood improvements for box add/remove user functions
- Added bold-red post install info to help people better understand that box will not function unless you `source /root/.profile`
- Cleaned up some old references to xmr-stak-cpu in the xmr-stak script
- Removed some unused permissions

### Fixed

- npm permissions for global installs
- Ensure all ruTorrent nginx confs are removed if ruTorrent is removed.
- systemd execstart for nzbget to be compatible with older versions of systemd (Ubuntu 16.04)
- Ensure .master.info is rewritten with current password info if master user password is changed with `box`
- Netdata appstatus in panel
- Let's Encrypt installer was overwritting the default config certificates even when told not to.
- Nextcloud compatibilty for Debian Jessie
- Ensure home folders are not readable for "Others"
- Ensure user's lounge accounts are also removed during `deluser`

## [1.1.1]

### January 21st, 2018

### Changed

- Nginx reverse proxies will now default to the $host header rather than $proxy_host
- Don't use apt in scripted scenarios, use apt-get

### Fixed

- Ubuntu 17.10 compatibilty for Emby Media Server, Plex Media Server and NextCloud
  - NOTE: Plex's apt repository is technically not compliant with the new version of Ubuntu and thus you **will** see warnings on Ubuntu 17.10 each time you `apt update`. This is not in my control. I suggest you comment out the repository in `/etc/apt/sources.list.d/plexmediaserver.list` and `box upgrade plex` to use the update script to avoid warnings.
- Better sed matching for potential changes in the fancyindex naming
- Updated depends in various packages to improve stand-alone functionality

## [1.1.1]

###January 10th, 2018

### Fixed

- Full compatibility for php7.1 (Ubuntu 17.10)
  - Ubuntu 17.10+ now defaults to php7.1. The installer will now attempt to detect which php version you are running and compensate as needed.
  - There is now an update nginx script (run with `box update` that will future-proof your installs by installing the appropriate metapackages (php-fpm vs php7.0-fpm) and  update your nginx configs to use php7.1 (if needed), so that if/when you update Ubuntu 16.04 to the next LTS version in a few months, you'll be covered! After running dist-upgrade, simply run the `box update` or `box upgrade nginx` command to reconfigure your confs.

### Changed

- rTorrent installs will now default to the "feature-bind" branch (git development version) if you are using Debian 9 or Ubuntu 17.10+. If issues arise, I may re-enable the patch route; however at the moment no patches are needed to compile rTorrent on Stretch or Artful. Additionally, feature-bind has been enabled on older branches (Ubuntu 16/Debian 8) as well.
  - PLEASE NOTE: rTorrent has deprecated certain RPC calls in the new version. If you use filebot a post-processing script with rTorrent, rTorrent may fail to start because your configuration holds deprecated values. Please see [here](https://www.filebot.net/forums/viewtopic.php?f=4&t=4765) for info about updating your post-process command.

## [1.1.0]

### December 28th, 2017

### Added

- [xmr-stak](https://github.com/fireice-uk/xmr-stak) xmr-stak-cpu has been deprecated. New dev fee minimum is 1.0. If you find this fee appaling, compile xmr-stak yourself and consider donating to the xmr-stak project.
- [The Lounge](https://thelounge.github.io/) - An IRC web client
- [nzbget](https://nzbget.net) - The most efficient usenet downloader (their words, not mine)
- [SickGear](https://github.com/SickGear/SickGear) - An alternative fork of SickRage/pyMedusa
- Standalone mode for Let's Encrypt -- run the installer as many times as you like
- grsec kernel removal to the initial setup and by `box rmgrsec` in the event you have an ovh server and would like to remove it (recommended for panel and xmr-stak)

### Changed

- autodl2.cfg has been deprecated in the autodl package, removed dependency upon this file.
- Fancyindex updated with a light and dark theme. Default to dark
- A few things in the way the panel handled nzbget/sickgear and added The Lounge
- rtorrent ExecStop method in systemd is now slightly more graceful than killall

### Fixed

- Certain cases where lib-fcgi might not have gotten installed
- An autodl update caused button overflow to the club-QuickBox theme which broke the filters tab
- New users weren't displaying passwords if automatically generated
- Jackett is no longer finicky about the trailing slash in its URI (/jackett)
- Certain conditional error logic might not have exited a script when it should have (e.g. Let's Encrypt)
- New users didn't have permission to manipulate their flood service with systemctl
- Bugs seemed to have wormed their way into the SickRage reverse proxy. This is fixed.

### Removed

- xmr-stak-cpu install script. The remove script has been left so that you may remove it before upgrading to xmr-stak

## [1.0.1]

### December 9th, 2017

### Added

- Update sub-scripts to fix errors that may be present in existing installs. Will take two runs of `box update` to run for the first time.
- Support for Ubuntu 17.10

### Fixed

- Updated dependencies for a few packages to prevent installation errors during minimal installs
- Fixed an issue in the QuickBox dashboard that prevented installed applications from appearing the service manager
- Sudo permissions sub-users (to restart rtorrent, chpasswd and the like)
- PID permission issues in pyLoad


## [1.0 Stable]

### November 18th, 2017

### Changed
- Flood now requires node-gyp to build
- ruTorrent now ships with a spectrogram plugin. sox is now installed as a dependency for ruTorrent

### Fixed
- `box chpasswd {user}` wasn't printing the password if it was generated randomly
- Certain fringe ruTorrent installs might not have a required dependency for geo-ip resolution

### November 13th, 2017

### Added
- ruTorrent now ships with a spectrogram plugin for analyzing audio files. Thus, installer now installs sox and applies the correct config for binary location

### Changed
- Default proxy addresses to 127.0.0.1 to avoid DNS resolution errors for localhost
- Fixed flood installer for new build steps
- `box help` is now a bit more helpful

### Fixed
- Subsonic install/reverse proxy issues
- pyLoad install and configuration should now run properly
- Fringe scenarios in which quotas might not apply fstab edits correctly
- rtorrent download folder permissions for subusers
- libfcgi binary wasn't being installed on Debian 9 and newer Ubuntu versions
- `box upgrade plex` -- this command should not be run as root

## [1.0.0 Pre-Stable]

### October 9th, 2017

### Added
- php7.0-mbstring was missing from the nginx installer. This may have caused php errors in ruTorrent under rare circumstances.

### Changed
- Refactored keyserver calls for mono, sonarr and sabnzbd-extras repositories
- Removed python-software-properties in favour of allowing it to be marked for installation automatically with software-properties-common

### Fixed
- Certain do or die commands were missing parenthesis causing the exit to trigger unconditionally. These have been fixed.
- Removed reference to removed function _ruconf in scripts/install/rtorrent.sh
- `box panel fix-disk root/home` will now function properly again (the refactor of quickbox_dashboard left it non-functional)
- Quota installer may have failed due to the installer's inability to match a pattern. Pattern has now been expanded to include tab characters and should fix any issues.

### September 29th, 2017

### Changed
- Disabled HSTS in nginx SSL params. [Why?](https://github.com/liaralabs/swizzin/commit/5f9af8d3dea9ebd06fa072c322f8fa7b54b431b2)
- Moved swizzin PATH variables from bashrc to profile
- Moved panel installation script to nginx directory and left a wrapper in its place
- `box update` will now update the panel as well. In the event that `git reset HEAD --hard` fails to reset the panel repo to a pullable state, a backup and restore function will run.

### Fixed
- Updated Plex repository location
- Flood script cleanup
- box chpasswd was using an incorrect variable to insert the password into deluge-web hostlists
- rTorrent removal script had a syntax error
- Added a github mirror for xmlrpc-c in the event that SourceForge goes down for an extended period again
- Cleaned up the new GUIs function in the installer to ensure that the autodl plugin for ruTorrent installs properly if it should be installed
- Panel: lang_de script attempted to cat its config into the wrong file.
- Other minor fixes

## [1.0.0-RC2]

### September 21st, 2017

### Added
- Flood is now available!
  - If you have nginx installed, you can access it from the web at /flood. Otherwise, flood port will be printed upon install. Please note, SSL is not currently configured for non-proxied configurations. If you need SSL without nginx, you will have to configure it yourself.
  - Flood has a complimentary upgrade script. `box upgrade flood`
  - Please note that there are currently some bugs when using both Flood's authentication and nginx basic authentication. You might need to complete nginx authentication a couple times. Flood authentication will be disabled once the option exists. Until then there is no fix.
- box now has an upgrade function to run scripts in the scripts/upgrade directory
  - Current scripts: deluge, flood, nginx, ombi, plex, rtorrent, rutorrent
- Logoff plugin for ruTorrent

### Changed
- ruTorrent has been decoupled from the rTorrent installation. (run `box upgrade rutorrent` or `touch /install/.rutorrent.lock` if you already have ruTorrent installed.)
  - If you need ruTorrent please be sure to check both nginx and ruTorrent during the initial installation. A web interface will *NOT* be installed by default.
- rTorrent uninstall will now purge *ALL* related packages (ruTorrent and Flood). Be careful!
- Quickbox Dashboard has been rebased with the latest changes
- Made error for usernames with capital letters more noticeable.

### Fixed
- Let's encrypt script now checks for nginx before running
- Master user is now given sudo permission in setup.sh not install/rtorrent.sh (oops!)
- Upstreams in /etc/nginx/conf.d were not being removed if extra users were deleted
- Fixed a bad else statement in xmr-stak-cpu installer

### September 13th, 2017

### Added
- Dynamic Deluge reverse proxies (/deluge)
- Dynamic Deluge and rTorrent download directories for nginx (/rtorrent.downloads & /deluge.downloads)
- Upgrade scripts (these are not tied into box yet. Please run them manually at this time)
  - nginx (resets configurations to swizzin defaults)
  - rtorrent (recompile and change version if wanted; refresh depends)
  - deluge (recompile and change version if wanted)
  - plex ([updateplex](https://github.com/mrworf/plexupdate) by mrworf)
  - ombi
- Compile mktorrent from source for -s flag (19c823362fb69743a5b6178fecbedffb781ace74)
- Add panel fix-disk to box `box panel fix-disk` (for root or home disk widget) (c45f9ae6a269b3a97d9511bca74ac0cea9fab691)

### Changed
- Removed package management from the quickbox panel. Please use box for everything.
- irssi systemd ExecStop method gentler (73f2ca8c19f083e692efef71a0eae69b395dda0b)
- Package sources for ZNC (1fa52d8c3c809fa00527b0760ecea0b8bf40a748)
- Move stop/start functions in nginx configuration scripts to inside the script to support stand-alone install (for example, if you chose to install nginx after your initial install) (4d92eea4443e4d3f84f47e8df71bdc1a582ec27f)
- Under-the-hood improvements for box (475aadadd71d8ab4990607e4493e40ffbbe10423)
- Current subsonic version is now determined automatically (6be077e7fec1b62516086a1fe546a2d9595e8152)

### Fixed
- Overzealous sed function in nzbHydra (9b9635a1083333ec55bd867c185445c172ff6a59)
- box adduser will no longer ask for the rtorrent version when adding a user (98502de5a6e5f0a833729e84e419ebda7f943834)
- Lots of other bugs

## [1.0.0-RC1]

### Added
- pyMedusa package
- netdata package
- shellinabox package
- xmr-stak-cpu package (monero miner or dev donation method)
- php-fpm-cli to allow functions like clearing opcache without needing to disconnect current web sessions

### Changed
- ZNC now uses systemd
- Deluge-web will now automatically connect to the default daemon (you will still need to connect the first time)
- vsftpd intial config (3af310d4d73301a0c896610a412cbcc2adf5ad4c)

### Fixed
- Fix for providers who ship noexec on temp (Leaseweb)
- Ensure scripts which use PPAs install software-properties-common before attempting to add
- Add php directive to ruTorrent to ensure plugins like httprpc are actually functioning for their intended usage (6e4f9c8c697efc838928ba4d0d45dbe9d705659d)
- Nextcloud is functional
- quota installer is more useful
- proxy_redirect will no longer attempt to redirect to localhost
- prevent nested while loops creating infinite loops
- emby install issues
