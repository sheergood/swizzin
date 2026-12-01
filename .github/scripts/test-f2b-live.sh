#!/bin/bash
# panel-f2b-collect against a real fail2ban server (its own config, database and log in a temporary folder, the
# default socket): active bans with their real start/end (a permanent jail too), jail_config as the server and the
# configuration have it, the ledger, and the same answers whether it talks to fail2ban's socket itself or runs
# fail2ban-client. Needs root and the fail2ban package; skipped when a fail2ban server is already running here.
set -uo pipefail
here=$(cd "$(dirname "$0")/../.." && pwd)
if fail2ban-client ping > /dev/null 2>&1; then
    echo "skip: a fail2ban server is already running here"
    exit 0
fi
t=$(mktemp -d)
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
cleanup() {
    fail2ban-client -c "$t/conf" stop > /dev/null 2>&1
    rm -rf "$t"
}
trap cleanup EXIT

cp -r /etc/fail2ban "$t/conf"
rm -rf "$t/conf/jail.d"/* "$t/conf/fail2ban.d"/* "$t/conf/jail.local" "$t/conf/fail2ban.local"
cat > "$t/conf/fail2ban.local" << EOF
[Definition]
logtarget = $t/fail2ban.log
dbfile = $t/fail2ban.sqlite3
dbpurgeage = 8d
EOF
printf '[Definition]\nfailregex = ^bad login from <HOST>$\ndatepattern = {NONE}\n' > "$t/conf/filter.d/swz-live.conf"
touch "$t/test.log"
cat > "$t/conf/jail.local" << EOF
[DEFAULT]
backend = polling
action = dummy[target=$t/dummy]

[swz-live]
enabled = true
filter = swz-live
logpath = $t/test.log
bantime = 600
findtime = 300
maxretry = 2
ignoreip = 127.0.0.1/8 10.9.0.0/16

[swz-perm]
enabled = true
filter = swz-live[mode=x]
logpath = $t/test.log
bantime = -1
EOF
fail2ban-client -c "$t/conf" -x start > /dev/null 2>&1 || { echo "FAIL fail2ban didn't start"; tail -20 "$t/fail2ban.log"; exit 1; }
for _ in $(seq 1 50); do fail2ban-client ping > /dev/null 2>&1 && break; sleep 0.2; done
fail2ban-client set swz-live banip 192.0.2.1 > /dev/null
fail2ban-client set swz-perm banip 192.0.2.2 2001:db8::7 > /dev/null
sleep 1

collect() {
    env SWZ_F2B_DB="$t/fail2ban.sqlite3" SWZ_F2B_OUT="$t/$1.json" SWZ_F2B_LEDGER="$t/ledger.sqlite3" \
        SWZ_F2B_CONF="$t/conf" "${@:2}" python3 "$here/scripts/panel-f2b-collect"
}
# a fail2ban-client that notes each time it's run: talking to the socket directly, it shouldn't be
mkdir "$t/bin"
printf '#!/bin/sh\necho "$*" >> %s/calls\nexec %s "$@"\n' "$t" "$(command -v fail2ban-client)" > "$t/bin/fail2ban-client"
chmod 755 "$t/bin/fail2ban-client"
: > "$t/calls"
TIMEFORMAT='%3U+%3S s of CPU'
cpu_socket=$({ time collect socket PATH="$t/bin:$PATH"; } 2>&1 | tail -1)
check "socket: fail2ban-client never started" "[[ ! -s '$t/calls' ]]"
cpu_client=$({ time collect client SWZ_F2B_CLIENT=fail2ban-client; } 2>&1 | tail -1)
echo "     one run, 2 jails: through the socket $cpu_socket, through fail2ban-client $cpu_client"
# shellcheck disable=SC2016
py='import json, sys
d = json.load(open(sys.argv[1]))
act = {(a["ip"], a["jail"]): a for a in d["active"]}
c = d["jail_config"]
ok = (d["running"] and d["ledger"]
      and act[("192.0.2.1", "swz-live")]["end"] - act[("192.0.2.1", "swz-live")]["start"] == 600
      and act[("192.0.2.2", "swz-perm")]["end"] is None and act[("2001:db8::7", "swz-perm")]["end"] is None
      and len(act) == 3
      and c["swz-live"] == {"bantime": 600, "findtime": 300, "maxretry": 2, "ignoreip": ["127.0.0.0/8", "10.9.0.0/16"],
                            "backend": "polling", "filter": "swz-live", "enabled": True}
      and c["swz-perm"]["bantime"] == -1 and c["swz-perm"]["filter"] == "swz-live[mode=x]")
if not ok:
    print(json.dumps({"active": d["active"], "jail_config": c}))
sys.exit(0 if ok else 1)'
check "socket: active bans with start/end, permanent ones null, jail_config" "python3 -c '$py' '$t/socket.json'"
check "fail2ban-client: the same" "python3 -c '$py' '$t/client.json'"
same='import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:])
keys = ("active", "jail_config", "jails", "running", "banned_now", "recent")
sys.exit(0 if all(a[k] == b[k] for k in keys) else 1)'
check "socket and fail2ban-client give identical data" "python3 -c '$same' '$t/socket.json' '$t/client.json'"
n=$(python3 -c "import sqlite3; print(sqlite3.connect('$t/ledger.sqlite3').execute('SELECT COUNT(*) FROM bans').fetchone()[0])")
check "ledger holds the 3 bans once ($n)" "[[ $n == 3 ]]"
check "ledger 0640" "[[ \$(stat -c %a '$t/ledger.sqlite3') == 640 ]]"
exit $fail
