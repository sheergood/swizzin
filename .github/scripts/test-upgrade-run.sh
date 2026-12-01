#!/bin/bash
# CI: scripts/panel-upgrade-run end to end, with systemctl/dpkg-query/apt-get and the app's upgrade
# script faked (the update check is faked too: it reports autobrr's version from its program file; the
# job itself reads the version from autobrrctl through panel-updates-check --installed).
#   - a good upgrade keeps the new program and data, keeps a rollback copy, and is in the history with
#     the version it installed even when the update check after it fails; the job holds its lock
#   - an upgrade script that installs nothing is reported as unchanged and keeps the Roll back copy
#   - Roll back puts back the old program AND its old database, holds the app, and the hold is honoured
#   - a rollback whose app doesn't come up is undone (the newer version runs again, the copy stays)
#   - an upgrade whose app doesn't come back puts back program and data, and keeps no rollback copy
#   - an upgrade whose script hangs and whose job then gets SIGTERM (systemd's start timeout or a stop)
#     puts back program and data, says so in the history, stops the script, and leaves no copy behind
#   - without free space for a copy of the data nothing is upgraded, and the reason says so
#   - hold / release through panel-upgrade say when they fail
#   - an apt "upgrade" that leaves the same version installed is reported as unchanged, not as done
#   - the app is never left stopped
# Run as root on a throwaway machine (it shadows systemctl/dpkg-query/apt-get in /usr/sbin while it
# runs and removes them at the end). Run it as the last step.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
for f in systemctl dpkg-query apt-get; do
    [[ ! -e /usr/sbin/$f ]] || { echo "::error::/usr/sbin/$f exists; refusing to shadow it"; exit 1; }
done
u=$(mktemp -d)
chmod 755 "$u"
cleanup() {
    rm -f /usr/sbin/systemctl /usr/sbin/dpkg-query /usr/sbin/apt-get
    [[ -n ${made_unit:-} ]] && rm -f /etc/systemd/system/swizzin-updates.service
    return 0
}
trap cleanup EXIT
[[ -e /etc/swizzin ]] || ln -s "$repo" /etc/swizzin
# kept where the users can't read it, like /etc/swizzin -> /root/... on a dev install
libdir=$(mktemp -d)
chmod 700 "$libdir"
install -m 755 "$repo/scripts/panel-upgrade-lib" "$libdir/panel-upgrade-lib"
export SWZ_UPG_LIB="$libdir/panel-upgrade-lib" SWZ_SETTLE=1 SWZ_UPG_CHECK="$repo/scripts/panel-updates-check"
fake=$(mktemp -d)
mkdir -p "$fake/upgrade"
[[ -e /usr/local/bin/swizzin ]] || ln -s "$fake" /usr/local/bin/swizzin
[[ -f /root/.master.info ]] || echo "ci:ci-Pass-123" > /root/.master.info
getent group swizzin > /dev/null || groupadd -r swizzin
master=$(cut -d: -f1 < /root/.master.info)
id "$master" > /dev/null 2>&1 || useradd -m -s /bin/bash "$master"
cfg=/home/${master}/.config/autobrr
mkdir -p "$cfg"
chown -R "${master}:" "/home/${master}/.config"
if [[ ! -f /etc/systemd/system/swizzin-updates.service ]]; then
    touch /etc/systemd/system/swizzin-updates.service
    made_unit=1
fi
U=/var/lib/swizzin/upgrades
mkdir -p "$U"

cat > /usr/sbin/systemctl << EOF
#!/bin/bash
U=$u
if [[ \$1 == is-active || \$1 == is-enabled ]]; then shift; [[ \$1 == -q ]] && shift; [[ -f \$U/\$1 ]]; exit; fi
case "\$1" in
    stop) rm -f "\$U/\$2" ;;
    start)
        if [[ \$2 == swizzin-updates.service ]]; then
            [[ -f \$U/checkfails ]] && exit 0
            v=1.0; grep -q new /usr/bin/autobrr && v=1.1
            printf '{"checked": %s, "apps": {"autobrr": {"installed": "%s"}}}' "\$(date +%s)" "\$v" > /var/lib/swizzin/updates.json
            exit 0
        fi
        if [[ \$2 == autobrr@* ]] && grep -q new /usr/bin/autobrr && [[ -f \$U/broken ]]; then exit 1; fi
        if [[ \$2 == autobrr@* ]] && grep -q old /usr/bin/autobrr && [[ -f \$U/brokenold ]]; then exit 1; fi
        touch "\$U/\$2" ;;
esac
exit 0
EOF
printf '#!/bin/bash\necho -n "1.41.5.9522-abc"\n' > /usr/sbin/dpkg-query
printf '#!/bin/bash\necho "apt-get $*"\nexit 0\n' > /usr/sbin/apt-get
chmod +x /usr/sbin/systemctl /usr/sbin/dpkg-query /usr/sbin/apt-get
cat > "$fake/upgrade/autobrr.sh" << EOF
#!/bin/bash
[[ -f $u/noop ]] && exit 0
flock -n $U/.job-autobrr.lock true && touch $u/unlocked
echo new > /usr/bin/autobrr; printf '#!/bin/sh\necho "Version: 1.1"\n' > /usr/bin/autobrrctl
echo migrated-schema > $cfg/autobrr.db
chown ${master}: $cfg/autobrr.db
if [[ -f $u/hang ]]; then # half done, then stuck (a download or apt that never returns)
    touch $u/hanging
    exec -a swz-upgrade-hang sleep 3600
fi
systemctl try-restart autobrr@${master}
EOF
cp -a /usr/bin/autobrr /tmp/autobrr.ci-keep 2> /dev/null || true
mkdir -p /install
touch /install/.autobrr.lock
reset() {
    echo old > /usr/bin/autobrr
    printf '#!/bin/sh\necho "Version: 1.0"\n' > /usr/bin/autobrrctl
    chmod 755 /usr/bin/autobrrctl
    echo old-schema > "$cfg/autobrr.db"
    echo wal > "$cfg/autobrr.db-wal"
    chown "${master}:" "$cfg/autobrr.db" "$cfg/autobrr.db-wal"
    touch "$u/autobrr@${master}"
    rm -f "$u/broken" "$u/brokenold" "$u/checkfails" "$u/noop" "$u/unlocked" "$u/hang" "$u/hanging"
    rm -rf "$U/snap/autobrr" "$U/holds.json"
    systemctl start swizzin-updates.service
}
L() { python3 -I "$SWZ_UPG_LIB" "$@"; }
state() { python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['state'])" "$U/$1.json"; }
last() { python3 -c "import json,sys; e=json.load(open(sys.argv[1]))['entries'][0]; print(e['action'], e['result'], e.get('from'), e.get('to'))" "$U/history.json"; }
fail() { echo "::error::$*"; tail -n 30 "$U"/*.log || true; exit 1; }

reset
touch "$u/checkfails" # the update check after it fails, so its answer stays 1.0
bash "$repo/scripts/panel-upgrade-run" autobrr --by "$master"
grep -q '"installed": "1.0"' /var/lib/swizzin/updates.json || fail "test broken: the update check ran"
rm -f "$u/checkfails"
[[ $(state autobrr) == "done" ]] || fail "good upgrade not reported done"
[[ ! -f $u/unlocked ]] || fail "the job didn't hold its lock while upgrading"
[[ $(cat /usr/bin/autobrr) == new && $(cat "$cfg/autobrr.db") == migrated-schema ]] || fail "good upgrade didn't keep the new program/data"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped after a good upgrade"
[[ ! -e /usr/bin/autobrr.panel-prev ]] || fail "old-style backup left behind"
[[ $(last) == "upgrade done 1.0 1.1" ]] || fail "history says '$(last)'"
grep -q '"autobrr"' "$U/rollback.json" || fail "no rollback copy offered after a good upgrade"
[[ $(stat -c %a "$U/snap") == 700 ]] || fail "copies readable by others"
echo "ok: good upgrade, in the history, rollback copy kept"

touch "$u/noop"
bash "$repo/scripts/panel-upgrade-run" autobrr --by "$master"
rm -f "$u/noop"
[[ $(state autobrr) == failed ]] || fail "an upgrade that installed nothing was reported $(state autobrr)"
[[ $(last) == "upgrade unchanged 1.1 None" ]] || fail "history says '$(last)'"
[[ $(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['autobrr']['previous'])" "$U/rollback.json") == 1.0 ]] ||
    fail "the Roll back copy was replaced by one of the same version"
[[ ! -e $U/snap/autobrr/new ]] || fail "the unused copy was left behind"
echo "ok: an upgrade that installs nothing is unchanged and keeps the Roll back copy"

touch "$u/brokenold"
bash "$repo/scripts/panel-upgrade-run" --rollback autobrr --by "$master"
[[ $(state autobrr) == failed ]] || fail "a rollback whose app didn't start was reported $(state autobrr)"
[[ $(cat /usr/bin/autobrr) == new && $(cat "$cfg/autobrr.db") == migrated-schema ]] || fail "failed rollback not undone"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped after an undone rollback"
[[ $(last) == "rollback failed 1.1 1.0" ]] || fail "history says '$(last)'"
grep -q '"autobrr"' "$U/rollback.json" || fail "rollback copy lost after an undone rollback"
rm -f "$u/brokenold"
echo "ok: a rollback that doesn't start is undone"

bash "$repo/scripts/panel-upgrade-run" --rollback autobrr --by "$master"
[[ $(state autobrr) == "done" ]] || fail "rollback not reported done: $(cat "$U/autobrr.json")"
[[ $(cat /usr/bin/autobrr) == old && $(cat "$cfg/autobrr.db") == old-schema && $(cat "$cfg/autobrr.db-wal") == wal ]] || fail "rollback didn't put back program + data"
[[ $(stat -c %U "$cfg/autobrr.db") == "$master" ]] || fail "restored database no longer belongs to $master"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped after the rollback"
[[ $(last) == "rollback done 1.1 1.0" ]] || fail "history says '$(last)'"
[[ $(L held autobrr) == 1.0 ]] || fail "not held after the rollback"
! grep -q '"autobrr"' "$U/rollback.json" || fail "rollback still offered after rolling back"
echo "ok: rollback restores program and data, holds the app"

bash "$repo/scripts/panel-upgrade-run" autobrr
[[ $(state autobrr) == failed && $(cat /usr/bin/autobrr) == old ]] || fail "a held app was upgraded"
L release autobrr
echo "ok: a held app isn't upgraded"

reset
touch "$u/broken"
bash "$repo/scripts/panel-upgrade-run" autobrr
[[ $(state autobrr) == failed ]] || fail "broken upgrade not reported failed"
[[ $(cat /usr/bin/autobrr) == old ]] || fail "old program not restored"
[[ $(cat "$cfg/autobrr.db") == old-schema && $(cat "$cfg/autobrr.db-wal") == wal ]] || fail "old database not restored with the old program"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped after the restore"
[[ $(last) == "upgrade restored 1.0 None" ]] || fail "history says '$(last)'"
! grep -q '"autobrr"' "$U/rollback.json" || fail "rollback offered after a failed upgrade"
echo "ok: broken upgrade restores program and data"

reset
touch "$u/hang"
# as systemd runs it: its own session; a start timeout or a stop sends SIGTERM
setsid bash "$repo/scripts/panel-upgrade-run" autobrr --by "$master" &
job=$!
for ((i = 0; i < 300; i++)); do
    [[ -f $u/hanging ]] && break
    sleep 0.1
done
[[ -f $u/hanging ]] || fail "test broken: the upgrade script never started"
[[ $(cat /usr/bin/autobrr) == new ]] || fail "test broken: the upgrade didn't get half way"
kill -TERM -- "-$job"
# like systemd, wait for every process of the job, not just its first one (flock, which ends at once)
for ((i = 0; i < 600; i++)); do
    pgrep -s "$job" > /dev/null || break
    sleep 0.1
done
! pgrep -s "$job" > /dev/null || fail "the interrupted job is still running a minute after SIGTERM"
wait "$job" || true
[[ $(state autobrr) == failed ]] || fail "an interrupted upgrade was reported $(state autobrr)"
grep -q "interrupted; the previous version was put back" "$U/autobrr.json" || fail "the state doesn't say so: $(cat "$U/autobrr.json")"
[[ $(cat /usr/bin/autobrr) == old ]] || fail "old program not put back after the job was interrupted"
[[ $(cat "$cfg/autobrr.db") == old-schema && $(cat "$cfg/autobrr.db-wal") == wal ]] || fail "old database not put back after the job was interrupted"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped after an interrupted upgrade"
[[ $(last) == "upgrade failed 1.0 None" ]] || fail "history says '$(last)'"
python3 -c "import json,sys; m=json.load(open(sys.argv[1]))['entries'][0]['message']; sys.exit('interrupted' not in m or 'put back' not in m)" "$U/history.json" ||
    fail "the history doesn't say it was interrupted"
[[ ! -e $U/snap/autobrr/new ]] || fail "the interrupted upgrade's copy was left behind"
! pgrep -f swz-upgrade-hang > /dev/null || fail "the stuck upgrade script was left running"
echo "ok: an interrupted upgrade puts the previous version back"

reset
SWZ_SPACE_MARGIN=$((1 << 50)) bash "$repo/scripts/panel-upgrade-run" autobrr
[[ $(state autobrr) == failed ]] || fail "an upgrade without room for a copy was reported $(state autobrr)"
grep -q "not enough free space" "$U/autobrr.json" || fail "the reason isn't the free space: $(cat "$U/autobrr.json")"
[[ $(cat /usr/bin/autobrr) == old && $(cat "$cfg/autobrr.db") == old-schema ]] || fail "upgraded without a copy of its data"
[[ -f $u/autobrr@${master} ]] || fail "autobrr left stopped"
[[ $(last) == "upgrade failed 1.0 None" ]] || fail "history says '$(last)'"
[[ ! -e $U/snap/autobrr/new ]] || fail "a half copy was left behind"
echo "ok: without room for a copy of the data nothing is upgraded"

out=$(bash "$repo/scripts/panel-upgrade" release autobrr) || fail "releasing an app that isn't held failed"
[[ $out == released ]] || fail "release said '$out'"
rc=0
err=$(SWZ_UPG_DIR=/dev/null/x bash "$repo/scripts/panel-upgrade" hold autobrr 2>&1 > /dev/null) || rc=$?
[[ $rc -eq 1 && $err == *"couldn't hold autobrr"* ]] || fail "a failed hold exited $rc: $err"
rc=0
out=$(SWZ_UPG_DIR=/dev/null/x bash "$repo/scripts/panel-upgrade" release autobrr 2> /dev/null) || rc=$?
[[ $rc -eq 1 && $out != released ]] || fail "a failed release exited $rc and said '$out'"
echo "ok: hold and release say when they fail"

touch /install/.plex.lock "$u/plexmediaserver"
bash "$repo/scripts/panel-upgrade-run" plex
[[ $(state plex) == failed ]] || fail "apt no-op reported as $(state plex)"
grep -q "nothing newer was installed" "$U/plex.log" || fail "apt no-op not explained in the log"
[[ $(last) == "upgrade unchanged"* ]] || fail "history says '$(last)'"
[[ -f $u/plexmediaserver ]] || fail "plex left stopped"
rm -f /install/.plex.lock
echo "ok: apt no-op reported as unchanged"

[[ -f /tmp/autobrr.ci-keep ]] && mv -f /tmp/autobrr.ci-keep /usr/bin/autobrr
echo "panel-upgrade-run ok"
