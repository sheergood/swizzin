#!/bin/bash
# CI: panel_restart_or_rollback puts back the panel's Python packages as well as its code, and
# remembers the commit that didn't start. pip, git, systemd and the health check are stubbed.
set -u
here=$(cd "$(dirname "$0")/../.." && pwd)
t=$(mktemp -d)
log=$t/log
export log
# shellcheck source=sources/functions/color_echo
. "$here/sources/functions/color_echo" 2> /dev/null
# shellcheck source=sources/functions/panel
. "$here/sources/functions/panel"
PANEL_VENV=$t/venv
PANEL_FAILED=$t/state/panel-failed-commit
mkdir -p "$PANEL_VENV/bin"
# a pip that keeps its installed packages in $t/pkgs (name==version per line)
cat > "$PANEL_VENV/bin/pip" << 'EOPIP'
#!/bin/bash
db=$(dirname "$0")/../../pkgs
case $1 in
    freeze) sort "$db" ;;
    install)
        shift
        while [[ $1 == -* && $1 != -r ]]; do shift; done
        [[ $1 == -r ]] || exit 2
        while IFS= read -r l; do
            n=${l%%==*}
            grep -viE "^${n}==" "$db" > "$db.new"
            echo "$l" >> "$db.new"
            mv "$db.new" "$db"
        done < "$2"
        ;;
    uninstall)
        shift
        # pip matches names case-insensitively, with - _ . all the same
        for n in "$@"; do
            [[ $n == -* ]] && continue
            n=$(tr 'A-Z_.' 'a-z--' <<< "$n")
            while IFS= read -r l; do
                [[ $(tr 'A-Z_.' 'a-z--' <<< "${l%%==*}") == "$n" ]] || echo "$l"
            done < "$db" > "$db.new"
            mv "$db.new" "$db"
        done
        ;;
esac
EOPIP
chmod +x "$PANEL_VENV/bin/pip"
calls=$t/calls
health=$t/health
panel_git() { echo "git $*" >> "$calls"; [[ $1 == rev-parse ]] && echo "bbbbbbbbbbbb"; return 0; }
systemctl() { echo "systemctl $*" >> "$calls"; }
# answers from $health in order: 1 = healthy, 0 = not
panel_healthy() {
    local a
    a=$(head -n1 "$health")
    sed -i 1d "$health"
    [[ $a == 1 ]]
}
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# the running panel's packages, then an upgrade that bumps one and adds one
printf 'Flask==2.0.3\nrequests==2.28.0\n' > "$t/pkgs"
frozen=$(panel_pip_snapshot)
check "snapshot taken to a new temp file" "[[ -s '$frozen' && '$frozen' == /tmp/swizzin-panel-pip.* ]]"
printf 'Flask==3.0.0\nrequests==2.28.0\nnew_dep==1.0\n' > "$t/pkgs"

# the new code doesn't start, the old one does after the rollback
printf '0\n1\n' > "$health"
: > "$calls"
panel_restart_or_rollback aaaaaaaaaaaa "$frozen" > /dev/null 2>&1
check "code rolled back" "grep -q 'git reset -q --hard aaaaaaaaaaaa' '$calls'"
check "packages back to the exact previous set" "[[ \$(sort '$t/pkgs' | tr '\n' ' ') == 'Flask==2.0.3 requests==2.28.0 ' ]]"
check "failed commit remembered" "[[ \$(cat '$PANEL_FAILED') == bbbbbbbbbbbb ]]"

# the next good start forgets it
printf '1\n' > "$health"
panel_restart_or_rollback aaaaaaaaaaaa "$frozen" > /dev/null 2>&1
check "a good start clears the failed commit" "[[ ! -e '$PANEL_FAILED' ]]"

# no snapshot (pip missing): rollback still works, nothing breaks
printf '0\n1\n' > "$health"
: > "$calls"
panel_restart_or_rollback aaaaaaaaaaaa "" > /dev/null 2>&1
check "rollback without a snapshot" "grep -q 'git reset -q --hard aaaaaaaaaaaa' '$calls'"
rm -f "$frozen"
rm -rf "$t"
exit $fail
