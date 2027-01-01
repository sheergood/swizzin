#!/bin/bash
# swizzin-metrics.service setup, box update's refresh and removal. Needs root.
#   1. with systemctl stubbed: the unit setup writes is exactly what box update's refresh keeps current, the
#      folder is 0750 swizzin:swizzin, a running service is restarted only when its unit changed, refresh never
#      creates or enables anything (and never a timer for it), remove takes everything away
#   2. where systemd runs (CI): the real service as the swizzin user in its sandbox, rows the panel can read
#      read-only, files 0640, and what's in memory written when it's stopped
set -u
log=$(mktemp)
export log
here=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=sources/functions/color_echo
. "$here/sources/functions/color_echo" 2> /dev/null
# shellcheck source=sources/functions/panel
. "$here/sources/functions/panel"
id swizzin > /dev/null 2>&1 || useradd -r swizzin -s /usr/sbin/nologin
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# ---- 1. stubbed
real_unit_dir=$PANEL_UNIT_DIR real_metrics_dir=$PANEL_METRICS_DIR real_src=$PANEL_METRICS_SRC real_bin=$PANEL_METRICS_BIN
PANEL_UNIT_DIR=$(mktemp -d)
scratch=$(mktemp -d)
PANEL_METRICS_DIR=$scratch/metrics
PANEL_METRICS_SRC=$here/scripts/panel-metrics-collect
PANEL_METRICS_BIN=$scratch/libexec/swizzin/panel-metrics-collect
calls=$(mktemp)
active=1 enable_rc=0
systemctl() {
    echo "systemctl $*" >> "$calls"
    [[ $1 == is-active ]] && return $active
    [[ $1 == enable ]] && return $enable_rc
    return 0
}
u=$PANEL_UNIT_DIR/swizzin-metrics.service
(panel_metrics_setup) > /dev/null 2>&1
check "setup succeeds" "[[ $? == 0 ]]"
check "unit written as panel_extra_unit has it" "cmp -s <(panel_extra_unit metrics service) '$u'"
check "runs as swizzin, low priority, 64M" "grep -q '^User=swizzin$' '$u' && grep -q '^Nice=19$' '$u' && grep -q '^IOSchedulingClass=idle$' '$u' && grep -q '^MemoryMax=64M$' '$u'"
check "no timer for it" "[[ ! -e $PANEL_UNIT_DIR/swizzin-metrics.timer ]]"
check "runs a copy the swizzin user can read (box update makes /etc/swizzin/scripts root-only)" "grep -qxF 'ExecStart=/usr/bin/python3 $PANEL_METRICS_BIN' '$u' && cmp -s '$PANEL_METRICS_SRC' '$PANEL_METRICS_BIN' && [[ \$(stat -c '%a %U' '$PANEL_METRICS_BIN') == '755 root' ]]"
check "folder 0750 swizzin:swizzin" "[[ \$(stat -c '%a %U:%G' '$PANEL_METRICS_DIR') == '750 swizzin:swizzin' ]]"
check "enabled and started" "grep -q '^systemctl enable -q --now swizzin-metrics.service$' '$calls'"
check "not restarted when it wasn't running" "! grep -q 'restart' '$calls'"
: > "$calls"
active=0
(panel_metrics_setup) > /dev/null 2>&1
check "setup again, same unit, running: no restart" "! grep -q 'restart' '$calls'"
printf '[Service]\nExecStart=/bin/true\n' > "$u"
(panel_metrics_setup) > /dev/null 2>&1
check "setup again, older unit, running: restarted" "grep -q '^systemctl restart swizzin-metrics.service$' '$calls'"
: > "$calls"
printf '[Service]\nExecStart=/bin/true\n' > "$u"
panel_extras_refresh > /dev/null 2>&1
check "refresh rewrites an older unit" "cmp -s <(panel_extra_unit metrics service) '$u'"
check "refresh applies it by try-restart only" "[[ \$(grep -E 'restart|enable|start|stop' '$calls' | tr '\n' ' ') == 'systemctl try-restart swizzin-metrics.service ' ]]"
check "refresh writes no timer" "[[ ! -e $PANEL_UNIT_DIR/swizzin-metrics.timer ]]"
: > "$calls"
panel_extras_refresh > /dev/null 2>&1
check "second refresh does nothing" "[[ ! -s '$calls' ]]"
echo "# an older copy" >> "$PANEL_METRICS_BIN"
panel_extras_refresh > /dev/null 2>&1
check "refresh replaces an older copy of the script and restarts it" "cmp -s '$PANEL_METRICS_SRC' '$PANEL_METRICS_BIN' && grep -q '^systemctl try-restart swizzin-metrics.service$' '$calls'"
: > "$calls"
rm -f "$u"
panel_extras_refresh > /dev/null 2>&1
check "refresh doesn't install it" "[[ ! -e '$u' && ! -s '$calls' ]]"
enable_rc=1
(panel_metrics_setup) > /dev/null 2>&1
check "a start that fails takes the new unit away again, so the next box update retries" "[[ $? != 0 && ! -e '$u' ]]"
panel_extra_unit metrics service > "$u"
(panel_metrics_setup) > /dev/null 2>&1
check "a start that fails leaves a unit that was already there (maybe disabled on purpose)" "[[ $? != 0 && -e '$u' ]]"
rm -f "$u"
enable_rc=0
(panel_metrics_setup) > /dev/null 2>&1
touch "$PANEL_METRICS_DIR/metrics.sqlite3"
panel_metrics_remove > /dev/null 2>&1
check "remove: disabled, unit, copy and history gone" "grep -q 'disable -q --now swizzin-metrics.service' '$calls' && [[ ! -e '$u' && ! -e '$PANEL_METRICS_DIR' && ! -e '$PANEL_METRICS_BIN' ]]"
unset -f systemctl
rm -rf "$PANEL_UNIT_DIR" "$scratch" "$calls"
PANEL_UNIT_DIR=$real_unit_dir PANEL_METRICS_DIR=$real_metrics_dir PANEL_METRICS_SRC=$real_src PANEL_METRICS_BIN=$real_bin

# ---- 2. the real service, where systemd runs
if [[ -d /run/systemd/system ]] && [[ -n ${CI:-} || ! -e /etc/systemd/system/swizzin-metrics.service ]]; then
    db=$PANEL_METRICS_DIR/metrics.sqlite3
    installed_script=0 made_etc=0
    [[ -e /etc/swizzin ]] || made_etc=1   # then it goes again after the test: later tests link the repo there
    if [[ ! -e /etc/swizzin/scripts/panel-metrics-collect ]]; then
        install -D -m 755 "$here/scripts/panel-metrics-collect" /etc/swizzin/scripts/panel-metrics-collect
        installed_script=1
    fi
    # as on a real server after box update (scripts/update/04-setpermissions.sh): root only
    scripts_mode=$(stat -c %a /etc/swizzin/scripts) script_mode=$(stat -c %a /etc/swizzin/scripts/panel-metrics-collect)
    chmod 700 /etc/swizzin/scripts /etc/swizzin/scripts/panel-metrics-collect
    panel_metrics_setup
    check "real: setup succeeds" "[[ $? == 0 ]]"
    check "real: running" "systemctl is-active -q swizzin-metrics.service"
    # right after the start, the main PID can still be systemd's executor (root) before it switches user and execs
    who=
    for _ in {1..20}; do
        who=$(ps -o user=,comm= -p "$(systemctl show -p MainPID --value swizzin-metrics.service)" 2> /dev/null)
        [[ $who == "swizzin "* ]] && break
        sleep .25
    done
    check "real: as the swizzin user (${who:-no process})" "[[ '$who' == 'swizzin '* ]]"
    sleep 22 # first write after 15 seconds of readings
    check "real: still running" "systemctl is-active -q swizzin-metrics.service"
    check "real: database 0640 swizzin:swizzin" "[[ \$(stat -c '%a %U:%G' '$db') == '640 swizzin:swizzin' ]]"
    count() { sudo -u swizzin python3 -c "import sqlite3,sys; c=sqlite3.connect('file:$db?mode=ro', uri=True); print(c.execute('SELECT COUNT(*) FROM raw').fetchone()[0])"; }
    n=$(count)
    check "real: the panel's user reads rows read-only ($n)" "[[ $n -ge 2 ]]"
    sleep 6
    systemctl stop swizzin-metrics.service
    m=$(count)
    check "real: stopping writes what was in memory ($n -> $m)" "[[ $m -gt $n ]]"
    check "real: stopped cleanly" "journalctl -u swizzin-metrics.service --no-pager -n 20 | grep -q 'panel-metrics-collect: stopped'"
    panel_metrics_remove
    check "real: removed" "! systemctl is-enabled -q swizzin-metrics.service 2> /dev/null && [[ ! -e /etc/systemd/system/swizzin-metrics.service && ! -e '$PANEL_METRICS_DIR' ]]"
    chmod "$scripts_mode" /etc/swizzin/scripts
    chmod "$script_mode" /etc/swizzin/scripts/panel-metrics-collect
    [[ $installed_script == 1 ]] && rm -f /etc/swizzin/scripts/panel-metrics-collect
    [[ $made_etc == 1 ]] && rm -rf /etc/swizzin
else
    echo "skip real service run (no systemd here, or a real swizzin-metrics.service is installed)"
fi
rm -f "$log"
exit $fail
