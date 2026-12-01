#!/bin/bash
# panel_sensors_setup must never lose the temperature timer to a busy package lock: run as root with apt,
# dpkg-lock, systemd and the driver check stubbed. A failing apt_install (it exits, like swizzin's real one
# when dpkg is locked) may cost ipmitool, never the timer.
set -u
log=$(mktemp); export log
here=$(cd "$(dirname "$0")/../.." && pwd)
. "$here/sources/functions/color_echo" 2> /dev/null
. "$here/sources/functions/panel"
calls=$(mktemp); lockn=$(mktemp); echo 0 > "$lockn"
systemd-detect-virt() { echo none; }
dmidecode() { echo "IPMI Device Information"; }
lsof() { local n=$(($(cat "$lockn") + 1)); echo $n > "$lockn"; [[ $n -le 3 ]]; }
sleep() { :; }
systemctl() { echo "systemctl $*" >> "$calls"; }
timeout() { echo "probe $*" >> "$calls"; }
apt_install() { echo_error "dpkg database is locked by apt-get. Please try again later"; exit 1; }
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
rm -f /etc/systemd/system/swizzin-sensors.service /etc/systemd/system/swizzin-sensors.timer
(panel_sensors_setup) > /dev/null 2>&1
rc=$?
check "setup finishes even though ipmitool couldn't install" "[[ $rc == 0 ]]"
check "timer and service written" "[[ -f /etc/systemd/system/swizzin-sensors.timer && -f /etc/systemd/system/swizzin-sensors.service ]]"
check "timer enabled" "grep -q 'enable -q --now swizzin-sensors.timer' '$calls'"
check "driver check still ran" "grep -q 'panel-sensors-collect --probe' '$calls'"
check "waited while the lock was busy" "[[ \$(cat '$lockn') -ge 4 ]]"
check "no controller on a VM" "! (systemd-detect-virt() { echo kvm; }; _panel_has_bmc)"
: > "$calls"
panel_extras_refresh > /dev/null 2>&1
check "setup writes what box update's refresh writes" "[[ ! -s '$calls' ]]"
rm -f /etc/systemd/system/swizzin-sensors.service /etc/systemd/system/swizzin-sensors.timer

# box update's refresh of the panel extras' units (fake unit directory): installed extras get the
# current unit files, missing ones aren't created, enabled/disabled state is never touched, and
# nothing runs when nothing changed
PANEL_UNIT_DIR=$(mktemp -d)
u=$PANEL_UNIT_DIR
printf '[Service]\nType=oneshot\nExecStart=/bin/bash /etc/swizzin/scripts/panel-smart-collect\n' > "$u/swizzin-smart.service"
panel_extra_unit smart timer > "$u/swizzin-smart.timer"
panel_extra_unit disk service > "$u/swizzin-disk.service"
panel_extra_unit disk timer > "$u/swizzin-disk.timer"
touch -d '2001-01-01' "$u/swizzin-disk.service" "$u/swizzin-disk.timer"
panel_extra_unit host service > "$u/swizzin-host.service"
printf '[Timer]\nOnUnitActiveSec=5h\n' > "$u/swizzin-host.timer"
printf '[Timer]\nOnUnitActiveSec=2min\n' > "$u/swizzin-f2b.timer" # service file lost
: > "$calls"
panel_extras_refresh > /dev/null 2>&1
check "SMART service gets the new TimeoutStartSec" "grep -q '^TimeoutStartSec=20min' '$u/swizzin-smart.service'"
check "SMART timer content kept" "cmp -s <(panel_extra_unit smart timer) '$u/swizzin-smart.timer'"
check "unchanged extras untouched" "[[ \$(stat -c %Y '$u/swizzin-disk.service') == \$(date -d 2001-01-01 +%s) && \$(stat -c %Y '$u/swizzin-disk.timer') == \$(date -d 2001-01-01 +%s) ]]"
check "changed timer rewritten" "cmp -s <(panel_extra_unit host timer) '$u/swizzin-host.timer'"
check "missing service of an installed extra written" "cmp -s <(panel_extra_unit f2b service) '$u/swizzin-f2b.service'"
check "extras that aren't installed aren't created" "[[ ! -e '$u/swizzin-sensors.timer' && ! -e '$u/swizzin-updates.service' ]]"
check "one daemon-reload" "[[ \$(grep -c '^systemctl daemon-reload' '$calls') == 1 ]]"
check "never enables, disables or starts" "! grep -qE 'systemctl (enable|disable|start|stop|mask)' '$calls'"
check "only changed timers are restarted, only if running" "[[ \$(grep 'try-restart' '$calls' | sort | tr '\n' ' ') == 'systemctl try-restart swizzin-f2b.timer systemctl try-restart swizzin-host.timer ' ]]"
: > "$calls"
panel_extras_refresh > /dev/null 2>&1
check "second refresh does nothing" "[[ ! -s '$calls' ]]"
rm -rf "$u"
rm -f "$calls" "$lockn" "$log"
exit $fail
