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
rm -f /etc/systemd/system/swizzin-sensors.service /etc/systemd/system/swizzin-sensors.timer "$calls" "$lockn" "$log"
exit $fail
