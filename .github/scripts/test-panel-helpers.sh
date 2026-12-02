#!/bin/bash
# CI: the panel's root helpers scripts/panel-f2b, panel-apt (+ panel-apt-run) and panel-power, and the sudo
# rules panel_sudoers writes for them (panel-box too; its own tests are test-panel-box.py).
#   panel-f2b    against a real fail2ban server with its own configuration folder and socket (never the
#                machine's own fail2ban): ban/unban, the refusals (loopback, own address, ignoreip, jails
#                that don't run, values out of range), set (file written, jail reloaded, value live),
#                rollback when fail2ban doesn't accept it or another file overrides it, symlinks refused,
#                ignore add/remove (the admin's swizzin-web.local kept, sshd's own list kept, the web jails
#                get it too), with fail2ban stopped, and the lock
#   panel-apt    list parsed from faked `apt list` output, refresh waiting for another apt, upgrade's
#                refusals (already running, app upgrade, apt lock held, box running), the systemd job it
#                starts, and panel-apt-run's state, log, package count, failure and a stop that lets apt finish
#   panel-power  restart/power-off/cancel/status with a faked shutdown and logind file, refused while an
#                upgrade runs, governor and power profile against a faked /sys and powerprofilesctl,
#                drop-caches against a faked /proc
#   panel_sudoers  a rule per helper only when the panel uses it; unchanged otherwise
# The helpers take their test folders from SWZ_*_TEST / SWZ_F2B_CONF only when root runs them directly
# (sudo always sets SUDO_USER), so SUDO_USER is cleared here. Needs root and the fail2ban package.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
unset SUDO_USER SUDO_UID SUDO_GID SUDO_COMMAND
T=$(mktemp -d)
chmod 755 "$T"
C=$T/f2b
cleanup() {
    [[ -S $T/f2b-run/f2b.sock ]] && fail2ban-client -c "$C" stop > /dev/null 2>&1
    [[ -n ${boxpid:-} ]] && kill "$boxpid" 2> /dev/null
    [[ -n ${lockpid:-} ]] && kill "$lockpid" 2> /dev/null
    rm -rf "$T"
    return 0
}
trap cleanup EXIT
fail() {
    echo "::error::$*"
    exit 1
}
expect() { # rc command...: runs it, output in $out
    local want=$1 rc=0
    shift
    out=$("$@" 2>&1) || rc=$?
    [[ $rc -eq $want ]] || fail "$* exited $rc, expected $want: $out"
}
getent group swizzin > /dev/null || groupadd -r swizzin

# ======================================================================================== panel-f2b
F="$repo/scripts/panel-f2b"
mkdir -p "$C/jail.d" "$C/fail2ban.d" "$T/f2b-run"
cp -a /etc/fail2ban/fail2ban.conf /etc/fail2ban/jail.conf /etc/fail2ban/paths-common.conf /etc/fail2ban/paths-debian.conf \
    /etc/fail2ban/filter.d /etc/fail2ban/action.d "$C/"
touch "$T/f2b-run/auth.log" "$T/f2b-run/panel.log"
cat > "$C/fail2ban.local" << EOF
[Definition]
socket = $T/f2b-run/f2b.sock
pidfile = $T/f2b-run/f2b.pid
logtarget = $T/f2b-run/f2b.log
dbfile = $T/f2b-run/f2b.sqlite3
EOF
cat > "$C/jail.d/00-ci.local" << EOF
[DEFAULT]
banaction = dummy
banaction_allports = dummy
backend = polling
[sshd]
enabled = true
logpath = $T/f2b-run/auth.log
[ci-test]
enabled = true
filter = sshd
logpath = $T/f2b-run/auth.log
ignoreip = 127.0.0.1/8 ::1 198.51.100.0/24
EOF
export SWZ_F2B_CONF=$C
fc() { fail2ban-client -c "$C" "$@"; }
fc -x start > /dev/null 2>&1 || { cat "$T/f2b-run/f2b.log" || true; fail "the test fail2ban server didn't start"; }
for _ in $(seq 1 20); do fc ping > /dev/null 2>&1 && break; sleep 0.5; done
[[ $(fc status) == *ci-test* ]] || fail "test jails not running: $(fc status)"
own=$(ip -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n1)

# requests refused before fail2ban is even asked
for args in "" "x" "unban" "unban 1.2.3" "unban 1.2.3.4 a b" "unban -x" "unban fe80::1%eth0" "unban 1.2.3.4/24" \
    "unban 1.2.3.4 ../x" "unban 1.2.3.4 DEFAULT" "ban 1.2.3.4" "ban 203.0.113.9 --x" "ban 127.0.0.1 ci-test" "ban ::1 ci-test" \
    "ban ::ffff:127.0.0.1 ci-test" "ban 0.0.0.0 ci-test" "ban 224.0.0.1 ci-test" "set ci-test bantime" "set ci-test bantime 59" \
    "set ci-test bantime 31536001" "set ci-test bantime -2" "set ci-test findtime -1" "set ci-test maxretry 0" "set ci-test maxretry 101" \
    "set ci-test maxretry 3x" "set ci-test maxretry 1e2" "set ci-test ignoreip 1" "set ci-test enabled 0" "set ci-test bantime 600 x" \
    "ignore" "ignore add" "ignore add example.com" "ignore add 0.0.0.0/0" "ignore add 10.0.0.0/7" "ignore add 2001:db8::/31" \
    "ignore add 1.2.3.4/33" "ignore add 1.2.3.4;id" "ignore flush 1.2.3.4" "ignore list x"; do
    read -ra av <<< "$args"
    expect 2 "$F" "${av[@]}"
done
expect 2 "$F" unban "1.2.3.4 ci-test"
expect 2 "$F" ban 203.0.113.9 "ci-test;id"
# ... and once fail2ban says what runs
expect 2 "$F" ban 203.0.113.9 nojail
expect 2 "$F" set nojail bantime 600
expect 2 "$F" unban 203.0.113.9 nojail
expect 2 "$F" ban 198.51.100.7 ci-test # in the jail's ignoreip
[[ $out == *ignore* ]] || fail "ignoreip refusal says: $out"
if [[ -n $own ]]; then
    expect 2 "$F" ban "$own" ci-test
    [[ $out == *own* ]] || fail "own-address refusal says: $out"
fi
echo "ok: panel-f2b refuses bad requests"

expect 0 "$F" ban 203.0.113.5 ci-test
[[ $(fc get ci-test banip) == *203.0.113.5* ]] || fail "203.0.113.5 not banned"
expect 0 "$F" unban 203.0.113.5 ci-test
[[ $(fc get ci-test banip) != *203.0.113.5* ]] || fail "203.0.113.5 still banned"
expect 1 "$F" unban 203.0.113.5 ci-test
[[ $out == *"isn't banned"* ]] || fail "unban of an address not banned says: $out"
expect 0 "$F" ban 2001:db8::5 sshd
expect 0 "$F" ban 203.0.113.6 sshd
expect 0 "$F" unban 203.0.113.6 # every jail
[[ $(fc get sshd banip) != *203.0.113.6* && $(fc get sshd banip) == *2001:db8::5* ]] || fail "unban from all jails: $(fc get sshd banip)"
expect 1 "$F" unban 203.0.113.6
echo "ok: panel-f2b bans and unbans"

P=$C/jail.d/zz-swizzin-panel.local
expect 0 "$F" set ci-test bantime 3600
expect 0 "$F" set ci-test maxretry 4
expect 0 "$F" set sshd findtime 900
[[ $(fc get ci-test bantime) == 3600 && $(fc get ci-test maxretry) == 4 && $(fc get sshd findtime) == 900 ]] ||
    fail "settings not live: $(fc get ci-test bantime) $(fc get ci-test maxretry) $(fc get sshd findtime)"
grep -q '^# managed by the swizzin panel' "$P" || fail "no header in $P"
[[ $(grep -c '^\[ci-test\]$' "$P") == 1 && $(grep -c '^bantime = 3600$' "$P") == 1 ]] || fail "panel file: $(cat "$P")"
[[ $(stat -c '%U %a' "$P") == "root 644" ]] || fail "panel file owner/mode $(stat -c '%U %a' "$P")"
expect 0 "$F" set ci-test bantime -1
[[ $(fc get ci-test bantime) == -1 ]] || fail "bantime -1 not live"
fc -t > /dev/null 2>&1 || fail "fail2ban -t fails after the panel's settings"
# a file read after the panel's sets maxretry: the change can't take effect, so it isn't kept
cp -p "$P" "$T/panel.before"
printf '[ci-test]\nmaxretry = 9\n' > "$C/jail.d/zzz-ci.local"
fc reload ci-test > /dev/null 2>&1
expect 1 "$F" set ci-test maxretry 3
cmp -s "$P" "$T/panel.before" || fail "rollback: the panel file changed: $(cat "$P")"
[[ $(fc get ci-test maxretry) == 9 ]] || fail "rollback: maxretry is $(fc get ci-test maxretry)"
rm -f "$C/jail.d/zzz-ci.local"
# a configuration fail2ban refuses: nothing kept, the jail still runs
printf '[ci-test]\nfilter = %%(nope)s\n' > "$C/jail.d/zz-ci-broken.local"
expect 1 "$F" set ci-test findtime 1200
[[ $out == *"didn't accept"* ]] || fail "rejected config says: $out"
cmp -s "$P" "$T/panel.before" || fail "rollback after -t: the panel file changed"
rm -f "$C/jail.d/zz-ci-broken.local"
fc reload ci-test > /dev/null 2>&1
[[ $(fc status) == *ci-test* ]] || fail "ci-test not running after rollback"
# symlinks are never written through
echo victim > "$T/victim"
mv "$P" "$T/panel.real"
ln -s "$T/victim" "$P"
expect 1 "$F" set ci-test maxretry 5
[[ $(cat "$T/victim") == victim && -L $P ]] || fail "wrote through a symlink"
rm -f "$P"
mv "$T/panel.real" "$P"
compgen -G "$C/jail.d/.*.tmp" > /dev/null && fail "temp files left in jail.d"
echo "ok: panel-f2b set writes, reloads and rolls back"

# ignore list: the admin's own swizzin-web.local is kept, entries normalised, no duplicates
W=$C/jail.d/swizzin-web.local
cat > "$W" << 'EOF'
# my own notes
[DEFAULT]
swizzin_ignoreip = 192.0.2.44
  198.51.100.9
mine = 1

[swizzin-panel]
maxretry = 5
EOF
expect 0 "$F" ignore add 203.0.113.0/24
expect 0 "$F" ignore add 203.0.113.7/24 # the same network
expect 0 "$F" ignore add 2001:DB8::10
grep -q '^# my own notes$' "$W" && grep -q '^mine = 1$' "$W" && grep -q '^maxretry = 5$' "$W" || fail "admin's lines lost: $(cat "$W")"
[[ $(grep '^swizzin_ignoreip' "$W") == "swizzin_ignoreip = 192.0.2.44 198.51.100.9 203.0.113.0/24 2001:db8::10" ]] ||
    fail "swizzin_ignoreip: $(grep '^swizzin_ignoreip' "$W")"
[[ $(grep -c '^ ' "$W" || true) == 0 ]] || fail "continuation line left: $(cat "$W")"
python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["sshd"] == ["203.0.113.0/24", "2001:db8::10"], d' "$("$F" ignore list)" ||
    fail "ignore list: $("$F" ignore list)"
# no [DEFAULT] ignoreip anywhere here: sshd gets loopback and the panel's list
[[ $(fc get sshd ignoreip) == *203.0.113.0/24* && $(fc get sshd ignoreip) == *127.0.0.0/8* ]] || fail "sshd ignoreip: $(fc get sshd ignoreip)"
# with an ignoreip of the admin's own (here the one swizzin's web setup writes) sshd keeps it and adds the panel's
printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 10.9.0.0/16\n' > "$C/paths-debian.local"
expect 0 "$F" ignore add 198.18.0.0/15
grep -qF 'ignoreip = %(known/ignoreip)s %(swizzin_panel_ignoreip)s' "$P" || fail "sshd doesn't keep the admin's ignoreip: $(cat "$P")"
for ip in 10.9.0.0/16 203.0.113.0/24 198.18.0.0/15 2001:db8::10; do
    [[ $(fc get sshd ignoreip) == *"$ip"* ]] || fail "sshd doesn't ignore $ip: $(fc get sshd ignoreip)"
done
[[ $(fc get ci-test ignoreip) != *198.18.0.0* ]] || fail "the panel's list reached a jail it isn't for"
# the swizzin web jails take swizzin_ignoreip
# shellcheck source=sources/functions/panel
(. "$repo/sources/functions/panel" && panel_f2b_web_render "$C" no yes)
printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 10.9.0.0/16\n' > "$C/paths-debian.local"
sed -i "s#^logpath = .*#logpath = $T/f2b-run/panel.log#" "$C/jail.d/swizzin-web.conf"
dump=$(fc -d 2> /dev/null | grep -F "['set', 'swizzin-panel', 'addignoreip'")
for ip in 192.0.2.44 203.0.113.0/24 198.18.0.0/15 10.9.0.0/16; do
    [[ $dump == *"'$ip'"* ]] || fail "swizzin-panel doesn't ignore $ip: $dump"
done
fc reload > /dev/null 2>&1
[[ $(fc status) == *swizzin-panel* ]] || fail "swizzin-panel jail didn't start"
expect 0 "$F" ignore remove 192.0.2.44 # the admin's own entry, from the panel
expect 0 "$F" ignore remove 203.0.113.0/24
expect 1 "$F" ignore remove 203.0.113.0/24
[[ $(grep '^swizzin_ignoreip' "$W") == "swizzin_ignoreip = 198.51.100.9 2001:db8::10 198.18.0.0/15" ]] || fail "after remove: $(grep '^swizzin_ignoreip' "$W")"
[[ $(fc get swizzin-panel ignoreip) != *192.0.2.44* && $(fc get swizzin-panel ignoreip) == *198.18.0.0/15* ]] ||
    fail "swizzin-panel live ignoreip: $(fc get swizzin-panel ignoreip)"
[[ $(fc get sshd ignoreip) != *203.0.113.0* ]] || fail "sshd still ignores 203.0.113.0/24"
expect 0 "$F" ignore remove 2001:db8::10
expect 0 "$F" ignore remove 198.18.0.0/15
grep -q '^\[sshd\]' "$P" && ! grep -q '^findtime' "$P" && fail "empty sshd section left: $(cat "$P")"
grep -q 'ignoreip' "$P" && fail "sshd ignoreip left once the list is empty: $(cat "$P")"
echo "ok: panel-f2b ignore keeps the admin's files and reaches sshd and the web jails"

# busy: another panel-f2b holds the lock
flock -o /run/swizzin-panel-f2b.test.lock sleep 10 &
lockpid=$!
sleep 0.5
expect 4 "$F" set ci-test maxretry 5
kill "$lockpid" 2> /dev/null || true
wait "$lockpid" 2> /dev/null || true
lockpid=""
# fail2ban stopped: changes to the files still work (checked with -t), live actions say it isn't running
fc stop > /dev/null 2>&1
expect 0 "$F" ignore add 192.0.2.99
grep -q '192.0.2.99' "$W" || fail "ignore add with fail2ban stopped"
expect 3 "$F" unban 192.0.2.1
expect 3 "$F" set sshd bantime 600
SWZ_F2B_CONF=$T/none expect 3 "$F" ban 203.0.113.9 sshd
echo "ok: panel-f2b with fail2ban stopped"
unset SWZ_F2B_CONF

# ======================================================================================== panel-apt
A=$T/apt
mkdir -p "$A/bin" "$A/var/lib/dpkg" "$A/run"
touch "$A/var/lib/dpkg/lock-frontend"
install -m 755 "$repo/scripts/panel-apt-run" "$A/panel-apt-run"
export SWZ_APT_TEST=$A
cat > "$A/bin/apt" << 'EOF'
#!/bin/bash
[[ $* == "list --upgradable" ]] || exit 99
echo "WARNING: apt does not have a stable CLI interface. Use with caution in scripts." >&2
cat << 'EOL'
Listing...
openssl/bookworm-security 3.0.15-1~deb12u1 amd64 [upgradable from: 3.0.14-1~deb12u2]
nginx-light/bookworm-updates,bookworm 1.22.1-9+deb12u1 all [upgradable from: 1.22.1-9]
libc6/stable-security 2.36-9+deb12u9 i386 [upgradable from: 2.36-9+deb12u8]
N: There is 1 additional version. Please use the '-a' switch to see it
EOL
EOF
cat > "$A/bin/apt-get" << EOF
#!/bin/bash
A=$A
EOF
cat >> "$A/bin/apt-get" << 'EOF'
echo "$* ${DEBIAN_FRONTEND:-}" >> "$A/apt-get.calls"
case " $* " in
    *" update "*)
        if [[ -f $A/locked-once ]]; then rm -f "$A/locked-once"; echo "E: Could not get lock /var/lib/apt/lists/lock. It is held by process 123 (apt-get)"; exit 100; fi
        if [[ -f $A/update-fails ]]; then echo "Err:1 http://deb.example.org bookworm Release"; echo "E: The repository 'http://deb.example.org bookworm Release' does not have a Release file."; exit 100; fi
        echo "Reading package lists..."; exit 0 ;;
    *" dist-upgrade "* | *" full-upgrade "* | *" autoremove "*) exit 98 ;;
    *" upgrade "*)
        [[ $DEBIAN_FRONTEND == noninteractive && " $* " == *" -y "* && $* == *--force-confold* ]] || exit 97
        [[ -f $A/upgrade-slow ]] && { sleep 3; touch "$A/apt-finished"; }
        if [[ -f $A/upgrade-fails ]]; then echo "E: Sub-process /usr/bin/dpkg returned an error code (1)"; exit 100; fi
        printf 'Reading package lists...\n\e[1mThe following packages will be upgraded:\e[0m\n  openssl nginx-light libc6\n3 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.\n'
        exit 0 ;;
esac
exit 96
EOF
cat > "$A/bin/systemctl" << EOF
#!/bin/bash
A=$A
EOF
cat >> "$A/bin/systemctl" << 'EOF'
case "$1" in
    is-active) [[ -f $A/active ]] ;;
    list-units) cat "$A/units" 2> /dev/null; exit 0 ;;
    *) exit 0 ;;
esac
EOF
cat > "$A/bin/systemd-run" << EOF
#!/bin/bash
A=$A
EOF
cat >> "$A/bin/systemd-run" << 'EOF'
[[ -f $A/run-fails ]] && exit 1
printf '%s\n' "$@" > "$A/systemd-run.args"
EOF
chmod 755 "$A"/bin/*
AP="$repo/scripts/panel-apt"
for args in "" "x" "dist-upgrade" "full-upgrade" "refresh x" "list x" "upgrade x" "upgrade --by" "upgrade --by x;id" "upgrade --by ../x" \
    "upgrade --by Root" "upgrade -y" "install vim" "upgrade --by a --by"; do
    read -ra av <<< "$args"
    expect 2 "$AP" "${av[@]}"
done
expect 0 "$AP" list
python3 - "$out" << 'EOF' || fail "panel-apt list: $out"
import json, sys
d = json.loads(sys.argv[1])
assert [p["name"] for p in d] == ["openssl", "nginx-light", "libc6"], d
assert d[0] == {"name": "openssl", "from": "3.0.14-1~deb12u2", "to": "3.0.15-1~deb12u1", "origin": "bookworm-security",
                "arch": "amd64", "security": True}, d[0]
assert d[1]["security"] is False and d[1]["origin"] == "bookworm-updates,bookworm" and d[2]["security"] is True, d
EOF
touch "$A/locked-once"
expect 0 "$AP" refresh
[[ $out == refreshed && $(grep -c '^update' "$A/apt-get.calls") == 2 ]] || fail "refresh didn't wait for the lock: $out"
touch "$A/update-fails"
expect 1 "$AP" refresh
[[ $out == *"does not have a Release file"* ]] || fail "refresh failure says: $out"
rm -f "$A/update-fails"
echo "ok: panel-apt list and refresh"

# upgrade: refused while something else runs
touch "$A/active"
expect 4 "$AP" upgrade
expect 4 "$AP" refresh
rm -f "$A/active"
echo "swizzin-upgrade-autobrr.service loaded active running swizzin panel: upgrade autobrr" > "$A/units"
expect 4 "$AP" upgrade
rm -f "$A/units"
python3 -c 'import fcntl,os,sys,time; fd=os.open(sys.argv[1],os.O_RDWR); fcntl.lockf(fd,fcntl.LOCK_EX); time.sleep(30)' "$A/var/lib/dpkg/lock-frontend" &
lockpid=$!
sleep 0.5
expect 4 "$AP" upgrade
[[ $out == *"apt or dpkg"* ]] || fail "apt lock refusal says: $out"
kill "$lockpid"
wait "$lockpid" 2> /dev/null || true
lockpid=""
bash -c 'exec -a "/usr/local/bin/box update" sleep 30' &
boxpid=$!
sleep 0.3
expect 4 "$AP" upgrade
kill "$boxpid"
wait "$boxpid" 2> /dev/null || true
boxpid=""
[[ ! -f $A/systemd-run.args ]] || fail "a refused upgrade started a job"
touch "$A/run-fails"
expect 1 "$AP" upgrade
grep -q '"state":"failed"' "$A/apt-upgrade.json" || fail "a job that didn't start isn't reported failed"
rm -f "$A/run-fails"
expect 0 "$AP" upgrade --by admin
[[ $out == started ]] || fail "upgrade printed $out"
for a in --unit=swizzin-apt-upgrade -p KillMode=mixed Type=oneshot --no-block "$A/panel-apt-run" --by admin; do
    grep -qxF -- "$a" "$A/systemd-run.args" || fail "systemd-run without $a: $(cat "$A/systemd-run.args")"
done
st() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d[sys.argv[2]])' "$A/apt-upgrade.json" "$1"; }
[[ $(st state) == running && $(st by) == admin && $(stat -c '%G %a' "$A/apt-upgrade.json") == "swizzin 640" ]] || fail "state after start: $(cat "$A/apt-upgrade.json")"
[[ $(stat -c '%G %a' "$A/apt-upgrade.log") == "swizzin 640" ]] || fail "log mode $(stat -c '%G %a' "$A/apt-upgrade.log")"
# the job itself
"$A/panel-apt-run" --by admin
[[ $(st state) == "done" && $(st packages) == 3 && $(st message) == "3 packages upgraded" && $(st reboot_required) == False ]] ||
    fail "job state: $(cat "$A/apt-upgrade.json")"
grep -q '3 upgraded' "$A/apt-upgrade.log" || fail "log: $(cat "$A/apt-upgrade.log")"
grep -q $'\e' "$A/apt-upgrade.log" && fail "colour codes left in the log"
grep -q 'dist-upgrade' "$A/apt-get.calls" && fail "dist-upgrade was run"
touch "$A/run/reboot-required"
"$A/panel-apt-run"
[[ $(st reboot_required) == True && $(st message) == *restart* ]] || fail "reboot-required: $(cat "$A/apt-upgrade.json")"
rm -f "$A/run/reboot-required"
touch "$A/upgrade-fails"
"$A/panel-apt-run"
[[ $(st state) == failed && $(st message) == *"dpkg returned an error"* ]] || fail "failed job: $(cat "$A/apt-upgrade.json")"
rm -f "$A/upgrade-fails"
# a stop lets apt finish first
touch "$A/upgrade-slow"
"$A/panel-apt-run" &
jobpid=$!
sleep 1
kill -TERM "$jobpid"
wait "$jobpid" || true
[[ -f $A/apt-finished && $(st state) == "done" && $(st packages) == 3 ]] || fail "stopped job: $(cat "$A/apt-upgrade.json")"
grep -q 'letting apt finish' "$A/apt-upgrade.log" || fail "stop not logged"
rm -f "$A/upgrade-slow"
echo "ok: panel-apt upgrade and panel-apt-run"
unset SWZ_APT_TEST

# ======================================================================================== panel-power
W=$T/pw
mkdir -p "$W/bin" "$W/proc/sys/vm" "$W/run/systemd/shutdown" "$W/sys/devices/system/cpu/cpufreq"
export SWZ_POWER_TEST=$W
cat > "$W/bin/shutdown" << EOF
#!/bin/bash
W=$W
EOF
cat >> "$W/bin/shutdown" << 'EOF'
printf '%s\n' "$@" > "$W/shutdown.args"
f=$W/run/systemd/shutdown/scheduled
case "$1" in
    -c) rm -f "$f" ;;
    -r | -P)
        m=reboot; [[ $1 == -P ]] && m=poweroff
        printf 'USEC=%s000000\nWARN_WALL=1\nMODE=%s\nWALL_MESSAGE=%s\n' "$(($(date +%s) + 60))" "$m" "$3" > "$f" ;;
    *) exit 1 ;;
esac
EOF
cp "$A/bin/systemctl" "$W/bin/systemctl"
sed -i "s#^A=.*#A=$W#" "$W/bin/systemctl"
chmod 755 "$W"/bin/*
PW="$repo/scripts/panel-power"
for args in "" "x" "halt" "reboot now" "reboot +5" "reboot -r" "reboot --by" "reboot --by x;id" "reboot --by root extra" "poweroff --by A" \
    "cancel x" "status x" "drop-caches 3" "governor a b" "governor ../x" "governor performance;id" "governor --x" "profile a b"; do
    read -ra av <<< "$args"
    expect 2 "$PW" "${av[@]}"
done
expect 0 "$PW" status
[[ $out == '{"pending": null, "at": null}' ]] || fail "status with nothing pending: $out"
expect 0 "$PW" reboot --by admin
[[ $(sed -n 1,2p "$W/shutdown.args" | tr '\n' ' ') == "-r +1 " && $(sed -n 3p "$W/shutdown.args") == *"by admin"* ]] || fail "shutdown args: $(cat "$W/shutdown.args")"
python3 -c 'import json,sys,time; d=json.loads(sys.argv[1]); assert d["pending"]=="reboot" and abs(d["at"]-time.time()-60)<5, d' "$out" || fail "reboot status: $out"
expect 0 "$PW" status
[[ $out == *'"pending": "reboot"'* ]] || fail "status after reboot: $out"
expect 0 "$PW" poweroff
[[ $(head -n1 "$W/shutdown.args") == -P && $out == *'"pending": "poweroff"'* ]] || fail "poweroff: $out"
expect 0 "$PW" cancel
[[ $(head -n1 "$W/shutdown.args") == -c && $out == '{"pending": null, "at": null}' && ! -f $W/run/systemd/shutdown/scheduled ]] || fail "cancel: $out"
rm -f "$W/shutdown.args"
echo "swizzin-apt-upgrade.service loaded active running swizzin panel: apt-get upgrade" > "$W/units"
expect 4 "$PW" reboot --by admin
[[ ! -f $W/shutdown.args ]] || fail "reboot went ahead during an upgrade"
rm -f "$W/units"
printf 'MemTotal: 1000 kB\nMemFree: 100 kB\n' > "$W/proc/meminfo"
: > "$W/proc/sys/vm/drop_caches"
expect 0 "$PW" drop-caches
[[ $out =~ ^[0-9]+$ && $(cat "$W/proc/sys/vm/drop_caches") == 1 ]] || fail "drop-caches: $out / $(cat "$W/proc/sys/vm/drop_caches")"
# governor: CPUs 0+1 share a policy (as in sysfs), 2 has its own
expect 3 "$PW" governor
cpu=$W/sys/devices/system/cpu
for p in 0 2; do
    mkdir -p "$cpu/cpufreq/policy$p"
    echo "performance powersave schedutil" > "$cpu/cpufreq/policy$p/scaling_available_governors"
    echo schedutil > "$cpu/cpufreq/policy$p/scaling_governor"
    echo intel_cpufreq > "$cpu/cpufreq/policy$p/scaling_driver"
done
mkdir -p "$cpu/cpu0" "$cpu/cpu1" "$cpu/cpu2"
ln -s ../cpufreq/policy0 "$cpu/cpu0/cpufreq"
ln -s ../cpufreq/policy0 "$cpu/cpu1/cpufreq"
ln -s ../cpufreq/policy2 "$cpu/cpu2/cpufreq"
expect 0 "$PW" governor
[[ $out == '{"current": "schedutil", "available": ["performance", "powersave", "schedutil"], "driver": "intel_cpufreq"}' ]] || fail "governor: $out"
expect 2 "$PW" governor ondemand
expect 0 "$PW" governor performance
[[ $(cat "$cpu/cpufreq/policy0/scaling_governor") == performance && $(cat "$cpu/cpufreq/policy2/scaling_governor") == performance ]] ||
    fail "governor not set on every CPU"
[[ $out == *'"current": "performance"'* ]] || fail "governor after set: $out"
# power profiles
expect 3 "$PW" profile
cat > "$W/bin/powerprofilesctl" << EOF
#!/bin/bash
W=$W
EOF
cat >> "$W/bin/powerprofilesctl" << 'EOF'
cur=$(cat "$W/profile" 2> /dev/null || echo balanced)
case "$1" in
    list) for p in performance balanced power-saver; do [[ $p == "$cur" ]] && printf '* %s:\n' "$p" || printf '  %s:\n' "$p"; printf '    Driver:     placeholder\n\n'; done ;;
    get) echo "$cur" ;;
    set) echo "$2" > "$W/profile" ;;
    *) exit 1 ;;
esac
EOF
chmod 755 "$W/bin/powerprofilesctl"
expect 0 "$PW" profile
[[ $out == '{"current": "balanced", "available": ["performance", "balanced", "power-saver"]}' ]] || fail "profile: $out"
expect 2 "$PW" profile turbo
expect 0 "$PW" profile power-saver
[[ $(cat "$W/profile") == power-saver && $out == *'"current": "power-saver"'* ]] || fail "profile set: $out"
echo "ok: panel-power"
unset SWZ_POWER_TEST

# ======================================================================================== panel_sudoers
# the function with its paths moved into a test folder
S=$T/sudo
mkdir -p "$S/scripts" "$S/core" "$S/sudoers.d"
for f in panel-systemctl panel-upgrade panel-upgrade-run panel-updates-check panel-upgrade-lib panel-f2b panel-apt panel-apt-run panel-power \
    panel-box panel-box-run; do
    install -m 700 "$repo/scripts/$f" "$S/scripts/$f"
done
install -d -m 700 "$S/scripts/panel-box.d"
install -m 700 "$repo/scripts/panel-box.d/whiptail" "$S/scripts/panel-box.d/whiptail"
sed -n '/^panel_sudoers() {/,/^}/p' "$repo/sources/functions/panel" |
    sed -e "s#/etc/swizzin/scripts#$S/scripts#g; s#/opt/swizzin/core#$S/core#g; s#/etc/sudoers.d#$S/sudoers.d#g" > "$S/fn.sh"
grep -q "$S/core" "$S/fn.sh" || fail "couldn't relocate panel_sudoers"
echo_warn() { echo "$*" >&2; }
# shellcheck source=/dev/null
. "$S/fn.sh"
echo 'PANEL_CTL = "/etc/swizzin/scripts/panel-systemctl"' > "$S/core/util.py"
echo 'PANEL_UPG = "/etc/swizzin/scripts/panel-upgrade"' > "$S/core/updates.py"
echo 'COLLECT = "scripts/panel-f2b-collect"  # panel-apt-run panel-powerful' > "$S/core/f2b.py"
panel_sudoers
cat > "$T/expected" << EOF
# managed by swizzin (panel_sudoers): app control only through the checked wrapper
Defaults:swizzin !logfile
Defaults:swizzin !syslog
Defaults:swizzin !pam_session

Cmnd_Alias   CMNDS = /usr/bin/quota
Cmnd_Alias   PANELCTL = $S/scripts/panel-systemctl
Cmnd_Alias   PANELUPG = $S/scripts/panel-upgrade

swizzin     ALL = (root) NOPASSWD: CMNDS, PANELCTL, PANELUPG
EOF
# sudo-rs (newer Ubuntu, e.g. GitHub's runners) doesn't know the logging settings: panel_sudoers leaves them out there
printf 'Defaults:swizzin !logfile\n' > "$T/probe" && chmod 440 "$T/probe"
visudo -cqf "$T/probe" > /dev/null 2>&1 || sed -i '/^Defaults:swizzin /d' "$T/expected"
diff "$T/expected" "$S/sudoers.d/panel" || fail "sudo rules changed for a panel that doesn't use the new helpers"
[[ $(stat -c %a "$S/scripts/panel-f2b") == 700 ]] || fail "an unused helper was made executable for all"
cat >> "$S/core/f2b.py" << 'EOF'
PANEL_F2B = "/etc/swizzin/scripts/panel-f2b"
APT = ["sudo", "-n", "/etc/swizzin/scripts/panel-apt", "list"]
EOF
echo 'PWR = "/etc/swizzin/scripts/panel-power"' > "$S/core/power.py"
echo 'BOX = "/etc/swizzin/scripts/panel-box"' > "$S/core/boxjobs.py"
panel_sudoers
for a in "Cmnd_Alias   PANELF2B = $S/scripts/panel-f2b" "Cmnd_Alias   PANELAPT = $S/scripts/panel-apt" \
    "Cmnd_Alias   PANELPWR = $S/scripts/panel-power" "Cmnd_Alias   PANELBOX = $S/scripts/panel-box" \
    "swizzin     ALL = (root) NOPASSWD: CMNDS, PANELCTL, PANELUPG, PANELF2B, PANELAPT, PANELPWR, PANELBOX"; do
    grep -qxF "$a" "$S/sudoers.d/panel" || fail "sudo rules without '$a': $(cat "$S/sudoers.d/panel")"
done
visudo -cqf "$S/sudoers.d/panel" || fail "visudo refuses the rules"
for f in panel-f2b panel-apt panel-apt-run panel-power panel-box panel-box-run panel-box.d/whiptail; do
    [[ $(stat -c '%U %a' "$S/scripts/$f") == "root 755" ]] || fail "$f is $(stat -c '%U %a' "$S/scripts/$f")"
done
rm -f "$S/core/updates.py"
panel_sudoers
grep -qxF "swizzin     ALL = (root) NOPASSWD: CMNDS, PANELCTL, PANELF2B, PANELAPT, PANELPWR, PANELBOX" "$S/sudoers.d/panel" ||
    fail "rules without panel-upgrade: $(cat "$S/sudoers.d/panel")"
echo "ok: panel_sudoers"
echo "all panel helper tests passed"
