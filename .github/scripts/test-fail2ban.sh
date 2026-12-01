#!/bin/bash
# CI: the swizzin web jails parse, fail2ban accepts them, and each filter matches exactly the lines it
# should (attacks yes; normal traffic, users' own .env/.git files, first visits without a password and
# injected text no). The jails keep the admin's own ignoreip, and fail2ban keeps 8 days of ban history
# unless the admin's fail2ban.local says otherwise. Needs root and the fail2ban package.
set -euo pipefail
cd "$(dirname "$0")/../.."
log=/tmp/swizzin-f2b-ci.log
export log
# shellcheck source=sources/functions/color_echo
. sources/functions/color_echo
# shellcheck source=sources/functions/panel
. sources/functions/panel
id swizzin > /dev/null 2>&1 || useradd -r swizzin -s /usr/sbin/nologin
mkdir -p /var/log/nginx
# the admin's own files, put back at the end
saved=$(mktemp -d)
for f in jail.local fail2ban.local jail.d/swizzin-web.local; do
    if [[ -f /etc/fail2ban/$f ]]; then cp -p "/etc/fail2ban/$f" "$saved/${f##*/}"; rm -f "/etc/fail2ban/$f"; fi
done
restore() {
    local f
    rm -f /etc/fail2ban/jail.local /etc/fail2ban/fail2ban.local /etc/fail2ban/jail.d/swizzin-web.local
    for f in jail.local fail2ban.local jail.d/swizzin-web.local; do
        if [[ -f $saved/${f##*/} ]]; then cp -p "$saved/${f##*/}" "/etc/fail2ban/$f"; fi
    done
    rm -rf "$saved"
}
trap restore EXIT
# what fail2ban would load: a jail's ignore list, the ban history length
ignored() { fail2ban-client -d 2> /dev/null | grep -F "['set', '$1', 'addignoreip'" || true; }
purgeage() { fail2ban-client -d 2> /dev/null | sed -nE "s/^\['set', 'dbpurgeage', '([^']+)'\]$/\1/p"; }

panel_f2b_web_setup
fail2ban-client -t
for f in "${PANEL_F2B_FILES[@]}" "$PANEL_F2B_DEFAULTS"; do [[ -f $f ]] || { echo "::error::$f missing"; exit 1; }; done

# ignoreip: stock config (no ignoreip anywhere) loads, loopback ignored
for j in swizzin-panel swizzin-scan; do
    grep -q "'127.0.0.1/8', '::1'" <<< "$(ignored $j)" || { echo "::error::$j: loopback not ignored: $(ignored $j)"; exit 1; }
done
# the admin's [DEFAULT] ignoreip in jail.local and swizzin_ignoreip both reach the web jails (live,
# without another setup run), and sshd keeps exactly the admin's list
printf '[DEFAULT]\nignoreip = 127.0.0.1/8 ::1 198.51.100.77 10.9.0.0/16\n' > /etc/fail2ban/jail.local
printf '[DEFAULT]\nswizzin_ignoreip = 192.0.2.44\n' > /etc/fail2ban/jail.d/swizzin-web.local
fail2ban-client -t > /dev/null
for j in swizzin-panel swizzin-nginx-auth swizzin-filebrowser swizzin-scan; do
    for ip in 198.51.100.77 10.9.0.0/16 192.0.2.44 127.0.0.1/8; do
        grep -qF "'$ip'" <<< "$(ignored $j)" || { echo "::error::$j doesn't ignore $ip: $(ignored $j)"; exit 1; }
    done
done
grep -qF "'192.0.2.44'" <<< "$(ignored sshd)" && { echo "::error::swizzin_ignoreip leaked into sshd"; exit 1; }
grep -qF "'198.51.100.77'" <<< "$(ignored sshd)" || { echo "::error::sshd lost the admin's ignoreip"; exit 1; }
echo "ok: the web jails keep the admin's ignoreip"
rm -f /etc/fail2ban/jail.local /etc/fail2ban/jail.d/swizzin-web.local
fail2ban-client -t > /dev/null || { echo "::error::config broken once the admin's ignoreip is gone"; exit 1; }

# ban history: 8 days, unless the admin's fail2ban.local says otherwise
[[ $(purgeage) == 8d ]] || { echo "::error::dbpurgeage is $(purgeage), expected 8d"; exit 1; }
printf '[Definition]\ndbpurgeage = 30d\n' > /etc/fail2ban/fail2ban.local
[[ $(purgeage) == 30d ]] || { echo "::error::fail2ban.local didn't win: $(purgeage)"; exit 1; }
rm -f /etc/fail2ban/fail2ban.local
echo "ok: fail2ban keeps 8 days of ban history"

t=$(mktemp -d)
cat > "$t/panel.log" << 'EOF'
2026-11-28T07:44:00+0530 swizzin-panel: login failed from 203.0.113.7
2026-11-28T07:44:05+0530 swizzin-panel: login failed from 2001:db8::5
2026-11-28T07:44:06+0530 swizzin-panel: something else from 198.51.100.1
EOF
cat > "$t/access.log" << 'EOF'
203.0.113.9 - - [28/Nov/2026:07:44:00 +0530] "GET /wp-login.php HTTP/1.1" 404 162 "-" "Mozilla/5.0"
203.0.113.9 - - [28/Nov/2026:07:44:01 +0530] "GET /.env HTTP/1.1" 404 162 "-" "curl"
203.0.113.9 - - [28/Nov/2026:07:44:02 +0530] "POST /vendor/phpunit/phpunit/src/Util/PHP/eval-stdin.php HTTP/1.1" 404 162 "-" "x"
203.0.113.9 - - [28/Nov/2026:07:44:03 +0530] "GET /.git/config HTTP/1.1" 403 162 "-" "x"
198.51.100.4 - prateek [28/Nov/2026:07:44:04 +0530] "GET /sonarr/api/v3/queue HTTP/2.0" 200 162 "-" "Mozilla"
198.51.100.4 - prateek [28/Nov/2026:07:44:05 +0530] "GET /static/js/glass.js?v=.env HTTP/2.0" 200 162 "-" "Mozilla"
198.51.100.4 - - [28/Nov/2026:07:44:06 +0530] "GET /environment HTTP/1.1" 404 162 "-" "x"
198.51.100.4 - - [28/Nov/2026:07:44:07 +0530] "GET /wp-login.php HTTP/1.1" 200 162 "-" "x"
198.51.100.5 - - [28/Nov/2026:07:44:08 +0530] "GET /x HTTP/1.1" 404 162 "GET /wp-login.php HTTP/1.1\" 404" "x"
203.0.113.10 - - [28/Nov/2026:07:44:09 +0530] "GET /phpmyadmin/index.php HTTP/1.1" 404 162 "-" "x"
203.0.113.10 - - [28/Nov/2026:07:44:10 +0530] "GET /cgi-bin/luci/;stok=/locale HTTP/1.1" 404 162 "-" "x"
203.0.113.10 - - [28/Nov/2026:07:44:11 +0530] "GET http://203.0.113.1/.env.production HTTP/1.1" 400 162 "-" "x"
198.51.100.6 - bob [28/Nov/2026:07:44:12 +0530] "PROPFIND /nextcloud/remote.php/dav/files/bob/proj/.git/objects/ab HTTP/1.1" 404 162 "-" "Nextcloud-desktop"
198.51.100.6 - bob [28/Nov/2026:07:44:13 +0530] "GET /nextcloud/remote.php/dav/files/bob/proj/.git/config HTTP/1.1" 404 162 "-" "Nextcloud-desktop"
198.51.100.6 - - [28/Nov/2026:07:44:14 +0530] "GET /filebrowser/api/resources/code/.env HTTP/2.0" 404 162 "-" "Mozilla"
198.51.100.6 - - [28/Nov/2026:07:44:15 +0530] "GET /fbquantum/api/resources?source=srv&path=/code/.git/config HTTP/2.0" 404 162 "-" "Mozilla"
198.51.100.6 - - [28/Nov/2026:07:44:16 +0530] "GET /?next=/wp-admin/ HTTP/2.0" 404 162 "-" "Mozilla"
198.51.100.6 - - [28/Nov/2026:07:44:17 +0530] "POST /autodiscover/autodiscover.xml HTTP/1.1" 404 162 "-" "Microsoft Office/16.0"
EOF
cat > "$t/fb.log" << 'EOF'
203.0.113.30 - - [28/Nov/2026:07:44:00 +0530] "POST /filebrowser/api/login HTTP/2.0" 403 10 "-" "Mozilla"
203.0.113.31 - - [28/Nov/2026:07:44:01 +0530] "POST /fbquantum/api/auth/login?username=admin HTTP/2.0" 401 10 "-" "Mozilla"
198.51.100.4 - - [28/Nov/2026:07:44:02 +0530] "POST /filebrowser/api/login HTTP/2.0" 200 400 "-" "Mozilla"
198.51.100.4 - - [28/Nov/2026:07:44:03 +0530] "GET /filebrowser/api/resources/ HTTP/2.0" 401 10 "-" "Mozilla"
198.51.100.4 - - [28/Nov/2026:07:44:04 +0530] "POST /fbquantum/api/auth/login?username=me HTTP/2.0" 200 400 "-" "Mozilla"
EOF
cat > "$t/error.log" << 'EOF'
2026/11/28 07:44:00 [error] 1234#1234: *5 user "admin": password mismatch, client: 203.0.113.20, server: example.com, request: "GET /sonarr HTTP/2.0", host: "example.com"
2026/11/28 07:44:01 [error] 1234#1234: *6 no user/password was provided for basic authentication, client: 198.51.100.4, server: example.com, request: "GET /sonarr HTTP/2.0", host: "example.com"
2026/11/28 07:44:02 [error] 1234#1234: *7 user "bob" was not found in "/etc/htpasswd", client: 203.0.113.21, server: example.com, request: "GET /radarr HTTP/2.0", host: "example.com"
EOF
check() { # log filter expected-matches expected-ip-list
    local out n ips
    out=$(fail2ban-regex -v "$t/$1" "/etc/fail2ban/filter.d/$2.conf")
    n=$(grep -oE '^Lines: [0-9]+ lines, [0-9]+ ignored, [0-9]+ matched' <<< "$out" | awk '{print $6}')
    ips=$(grep -oE '^\|\s+[0-9a-f.:]+\s+(Mon|Tue|Wed|Thu|Fri|Sat|Sun) ' <<< "$out" | awk '{print $2}' | sort -u | tr '\n' ' ')
    if [[ $n != "$3" || $ips != "$4" ]]; then
        echo "::error::$2 matched $n line(s) from [$ips], expected $3 from [$4]"
        echo "$out"
        exit 1
    fi
    echo "ok: $2 matched $n line(s) from [$ips]"
}
check panel.log swizzin-panel 2 "2001:db8::5 203.0.113.7 "
check access.log swizzin-scan 7 "203.0.113.10 203.0.113.9 "
check fb.log swizzin-filebrowser 2 "203.0.113.30 203.0.113.31 "
check error.log nginx-http-auth 2 "203.0.113.20 203.0.113.21 "

# swizzin-nginx-auth asks panel-f2b-known-ip before counting a failure
grep -qF "['set', 'swizzin-nginx-auth', 'ignorecommand', '/usr/bin/python3 -I /etc/swizzin/scripts/panel-f2b-known-ip <ip>']" \
    <<< "$(fail2ban-client -d 2> /dev/null)" || { echo "::error::swizzin-nginx-auth has no ignorecommand"; exit 1; }
# a stale password (signed in at that page earlier) is let off; guessing and a made-up header aren't
k=$(mktemp -d)
now=$(date '+%d/%b/%Y:%H:%M:%S %z') old=$(date -d '-3 days' '+%d/%b/%Y:%H:%M:%S %z') ed=$(date '+%Y/%m/%d %H:%M:%S')
cat > "$k/error.log" << EOF
$ed [error] 1#1: *1 user "me": password mismatch, client: 203.0.113.50, server: _, request: "POST /rutorrent/plugins/httprpc/action.php HTTP/2.0", host: "example.com"
$ed [error] 1#1: *2 user "me": password mismatch, client: 2001:db8::50, server: _, request: "GET /sonarr/ HTTP/2.0", host: "example.com"
$ed [error] 1#1: *3 user "admin": password mismatch, client: 203.0.113.60, server: _, request: "GET /sonarr/ HTTP/2.0", host: "example.com"
$ed [error] 1#1: *4 user "admin": password mismatch, client: 203.0.113.61, server: _, request: "GET /sonarr/ HTTP/2.0", host: "example.com"
$ed [error] 1#1: *5 user "me" was not found in "/etc/htpasswd", client: 203.0.113.62, server: _, request: "GET /radarr/ HTTP/2.0", host: "example.com"
EOF
cat > "$k/access.log" << EOF
203.0.113.50 - me [$now] "POST /rutorrent/plugins/httprpc/action.php HTTP/2.0" 200 120 "-" "Mozilla"
2001:db8::50 - me [$now] "GET /sonarr/?x=1 HTTP/2.0" 200 120 "-" "Mozilla"
203.0.113.60 - admin [$now] "GET /sonarr/ HTTP/2.0" 401 120 "-" "hydra"
203.0.113.60 - admin [$now] "GET /fbquantum/ HTTP/2.0" 200 120 "-" "hydra"
203.0.113.61 - admin [$old] "GET /sonarr/ HTTP/2.0" 200 120 "-" "Mozilla"
203.0.113.62 - - [$now] "GET /radarr/ HTTP/2.0" 200 120 "-" "Mozilla"
EOF
known_ip() { SWZ_NGINX_LOGS=$k python3 -I scripts/panel-f2b-known-ip "$1"; }
for ip in 203.0.113.50 2001:db8::50; do
    known_ip "$ip" || { echo "::error::panel-f2b-known-ip: $ip signed in at that page, still counted"; exit 1; }
done
for ip in 203.0.113.60 203.0.113.61 203.0.113.62 203.0.113.99 'x;id' ''; do
    if known_ip "$ip"; then echo "::error::panel-f2b-known-ip let '$ip' off"; exit 1; fi
done
rm -rf "$k"
echo "ok: panel-f2b-known-ip lets off stale passwords only"

# a second run changes nothing; remove takes everything away again
before=$(md5sum "${PANEL_F2B_FILES[@]}" "$PANEL_F2B_DEFAULTS")
panel_f2b_web_setup
[[ $before == "$(md5sum "${PANEL_F2B_FILES[@]}" "$PANEL_F2B_DEFAULTS")" ]] || { echo "::error::second run changed the files"; exit 1; }
panel_f2b_web_remove
for f in "${PANEL_F2B_FILES[@]}" "$PANEL_F2B_DEFAULTS"; do [[ ! -e $f ]] || { echo "::error::$f left behind"; exit 1; }; done
fail2ban-client -t
[[ $(purgeage) == 1d ]] || { echo "::error::dbpurgeage after remove is $(purgeage)"; exit 1; }

# an admin's own paths-debian.local is never touched; the jails then work without the admin's ignoreip
printf '# mine\n[DEFAULT]\n' > "$PANEL_F2B_DEFAULTS"
panel_f2b_web_setup
[[ $(cat "$PANEL_F2B_DEFAULTS") == "$(printf '# mine\n[DEFAULT]')" ]] || { echo "::error::admin's $PANEL_F2B_DEFAULTS changed"; exit 1; }
fail2ban-client -t > /dev/null
grep -qF "'127.0.0.1/8'" <<< "$(ignored swizzin-panel)" || { echo "::error::no loopback without the defaults file"; exit 1; }
panel_f2b_web_remove
[[ -f $PANEL_F2B_DEFAULTS ]] || { echo "::error::remove deleted the admin's $PANEL_F2B_DEFAULTS"; exit 1; }
rm -f "$PANEL_F2B_DEFAULTS"
echo "fail2ban web jails ok"
