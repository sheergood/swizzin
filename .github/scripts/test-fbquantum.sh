#!/usr/bin/env bash
# CI: render the FileBrowser Quantum config swizzin writes, create the account the way the installer
# does, run the newest stable release on its unix socket, and check: password login gives an admin
# account that can browse, upload, overwrite, download, share and delete; wrong passwords and stray
# headers get nothing; nothing listens on TCP; only nginx can open the socket (not a user who is merely
# in www-data, like every swizzin user) and a reload is enough for nginx to get the socket's group.
# Then runs scripts/upgrade/fbquantum.sh against a stand-in systemctl and a private copy of /etc:
# a config version 4 setup moves to 5 with its database kept, and a new version that writes to its
# database and crashes is rolled back to the database exactly as it was (its -wal is not replayed).
# Needs root (creates throwaway users and the fbquantum-sock group).
# Usage: sudo bash .github/scripts/test-fbquantum.sh
#        FBQ_CI_BIN=/path/to/filebrowser uses that binary instead of downloading the newest release.
set -euo pipefail
cd "$(dirname "$0")/../.."
echo_error() { echo "ERROR: $*" >&2; }
echo_warn() { echo "WARN: $*" >&2; }
echo_log_only() { :; }
_os_arch() { dpkg --print-architecture; }
apt_install() { apt-get install -y -q "$@" > /dev/null; }
log=/dev/null
# shellcheck source=sources/functions/fbquantum
. sources/functions/fbquantum

u=fbqci other=fbqcix pass='ci-Pass-123'
id "$u" > /dev/null 2>&1 || useradd -m "$u"
id "$other" > /dev/null 2>&1 || useradd -m -G www-data "$other"    # like box adduser: in www-data
home="/home/${u}" conf="/home/${u}/.config/fbquantum"
work=/tmp/fbqci
pkill -u "$u" -f filebrowser || true
rm -rf "$work" "$conf"
mkdir -p "${work}/run" && chown "$u": "${work}/run" && chmod 0711 "${work}/run"
FBQ_BIN="${work}/filebrowser"
FBQ_SOCK="${work}/run/fbquantum.sock"
command -v nginx > /dev/null || { apt-get update -q > /dev/null && apt_install nginx; }

if [[ -n ${FBQ_CI_BIN:-} ]]; then
    cp "$FBQ_CI_BIN" "$FBQ_BIN"
else
    read -r tag url sum <<< "$(fbquantum_latest_stable)" || true
    [[ -n $tag && -n $url && $url != null ]] || { echo "Couldn't get the FileBrowser Quantum release list from GitHub"; exit 1; }
    curl -fsSL --retry 3 -o "$FBQ_BIN" "$url"
    [[ -n $sum ]] && echo "${sum}  ${FBQ_BIN}" | sha256sum -c --quiet -
fi
chmod 755 "$FBQ_BIN"
tag="$(fbquantum_installed_version)"
echo "testing ${tag}"

fail=0
check() { if [[ $2 == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; fail=1; fi; }
die() { echo "FAIL $*"; exit 1; }
ngxuser="$(fbquantum_nginx_user)"

# nginx started before its user is in the socket's group, so the reload check below means something
groupdel "$FBQ_SOCK_GROUP" 2> /dev/null || true
mkdir -p "${work}/nginx"
cat > "${work}/nginx/nginx.conf" << NGINX
user ${ngxuser};
worker_processes 1;
pid ${work}/nginx/nginx.pid;
error_log ${work}/nginx/error.log;
events {}
http {
    access_log off;
    client_body_temp_path ${work}/nginx/body;
    proxy_temp_path ${work}/nginx/proxy;
    fastcgi_temp_path ${work}/nginx/fastcgi;
    uwsgi_temp_path ${work}/nginx/uwsgi;
    scgi_temp_path ${work}/nginx/scgi;
    server {
        listen 127.0.0.1:18089;
        location /fbquantum/ { proxy_pass http://unix:${FBQ_SOCK}; }
    }
}
NGINX
nginx -c "${work}/nginx/nginx.conf"

cleanup() {
    pkill -u "$u" -f filebrowser || true
    [[ -f ${work}/nginx/nginx.pid ]] && kill "$(cat "${work}/nginx/nginx.pid")" 2> /dev/null || true
    grep -hE "ERROR|FATAL" "${work}"/*.log 2> /dev/null || true
}
trap cleanup EXIT

# the socket's group: nginx's user and nobody else
fbquantum_socket_group
gpasswd -a "$other" "$FBQ_SOCK_GROUP" > /dev/null
fbquantum_socket_group
check "socket group has only nginx's user" "$(getent group "$FBQ_SOCK_GROUP" | cut -d: -f4)" "$ngxuser"

fbquantum_write_config "$u" "$conf"
fbquantum_set_account "$u" "$conf" "$pass" > "${work}/account.log" 2>&1 || { cat "${work}/account.log"; exit 1; }
check "config version marker" "$(fbquantum_config_version "${conf}/config.yaml")" "$FBQ_CONFIG_VERSION"
check "config: socket group" "$(grep -c "socketGroup: \"${FBQ_SOCK_GROUP}\"" "${conf}/config.yaml")" 1
check "config: headers trusted only from nginx's uid" "$(grep -oE 'unixSocketTrusted[A-Za-z]+: \[[0-9]+\]' "${conf}/config.yaml")" "unixSocketTrustedUIDs: [$(id -u "$ngxuser")]"
for f in hello keep recent; do echo "$f" > "${home}/${f}.txt" && chown "$u": "${home}/${f}.txt"; done

(cd "$conf" && runuser -u "$u" -g "$u" -G "$FBQ_SOCK_GROUP" -- "$FBQ_BIN" -c "${conf}/config.yaml" > "${work}/run.log" 2>&1 &)
fbquantum_healthy || { cat "${work}/run.log"; die "Quantum did not answer on its socket"; }

jar="${work}/cookies"
login() { curl -s -o /dev/null -w '%{http_code}' --unix-socket "$FBQ_SOCK" -c "$jar" -X POST "http://localhost/fbquantum/api/auth/login?username=${u}" -H "X-Password: $1"; }
q() { curl -s --unix-socket "$FBQ_SOCK" -b "$jar" "$@"; }
code() { q -o /dev/null -w '%{http_code}' "$@"; }
share() { code -X POST http://localhost/fbquantum/api/share -H 'Content-Type: application/json' -d "{\"path\":\"$1\",\"source\":\"${u}\"}"; }
shared() { q "http://localhost/fbquantum/api/share/list" | grep -c "\"path\":\"$1\"" || true; }
as() { local who="$1"; shift; runuser -u "$who" "$@" -- curl -s -o /dev/null -m 5 -w '%{http_code}' --unix-socket "$FBQ_SOCK" "http://localhost/fbquantum/" || true; }

check "wrong password refused" "$(login nope)" 401
check "password login" "$(login "$pass")" 200
perms="$(q "http://localhost/fbquantum/api/users?username=self" | python3 -c 'import sys,json; d=json.load(sys.stdin); p=d["permissions"]; print(d["username"], d["loginMethod"], p["admin"], p["share"], p["api"])')"
check "account (user, method, admin, share, api)" "$perms" "${u} password True True True"
check "list home" "$(code "http://localhost/fbquantum/api/resources?source=${u}&path=%2F")" 200
check "upload" "$(code -X POST "http://localhost/fbquantum/api/resources?source=${u}&path=%2Fci.txt" --data-binary hi)" 200
check "overwrite" "$(code -X POST "http://localhost/fbquantum/api/resources?source=${u}&path=%2Fci.txt&override=true" --data-binary hi2)" 200
check "download" "$(q "http://localhost/fbquantum/api/raw?source=${u}&file=%2Fhello.txt")" hello
check "share" "$(share /hello.txt)" 200
check "delete" "$(code -X DELETE "http://localhost/fbquantum/api/resources?source=${u}&path=%2Fci.txt")" 200
check "no session = not signed in" "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$FBQ_SOCK" "http://localhost/fbquantum/api/users?username=self")" 401
check "proxy header grants nothing" "$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$FBQ_SOCK" -H "X-Swizzin-User: ${u}" "http://localhost/fbquantum/api/users?username=self")" 401
check "no TCP listener" "$(ss -Htlnp | grep -c filebrowser || true)" 0

# who can open the socket
check "socket mode/group" "$(stat -c '%a %G' "$FBQ_SOCK")" "660 ${FBQ_SOCK_GROUP}"
check "a user in www-data can't connect" "$(as "$other")" 000
check "...not even with www-data as primary group" "$(as "$other" -g www-data)" 000
check "nginx's user can connect" "$(as "$ngxuser")" 200
check "nginx workers from before the group: no access yet" "$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:18089/fbquantum/ || true)" 502
nginx -c "${work}/nginx/nginx.conf" -s reload
got=""
for _ in $(seq 1 20); do
    got="$(curl -s -o /dev/null -m 5 -w '%{http_code}' http://127.0.0.1:18089/fbquantum/ || true)"
    [[ $got == 200 ]] && break
    sleep 0.5
done
check "after nginx -s reload its workers can connect" "$got" 200
kill "$(cat "${work}/nginx/nginx.pid")"
pkill -u "$u" -f filebrowser || true
sleep 1

# ---- box upgrade fbquantum, against a private copy of /etc and a stand-in systemctl ----
root="${work}/root"
mkdir -p "${root}"/{bin,tmp,install,opt,run,systemd,nginx/apps,nginx/snippets} "${root}/swizzin/sources/functions" "${root}/swizzin/scripts/upgrade" "${root}/swizzin/scripts/nginx"
rw() {
    sed -e "s|/etc/swizzin/|${root}/swizzin/|g" -e "s|/etc/systemd/system/|${root}/systemd/|g" -e "s|/etc/nginx/|${root}/nginx/|g" \
        -e "s| /install/| ${root}/install/|g" -e "s|/opt/fbquantum|${root}/opt|g" -e "s|/run/fbquantum/|${root}/run/|g" "$1" > "$2"
}
rw sources/functions/fbquantum "${root}/swizzin/sources/functions/fbquantum"
rw scripts/upgrade/fbquantum.sh "${root}/swizzin/scripts/upgrade/fbquantum.sh"
rw scripts/nginx/fbquantum.sh "${root}/swizzin/scripts/nginx/fbquantum.sh"
cat >> "${root}/swizzin/sources/functions/fbquantum" << 'FAKE'
# test: the "newest release" is whatever FAKE_LATEST says, and downloading it copies FAKE_NEW_BIN
fbquantum_latest_stable() { echo "${FAKE_LATEST:-} https://example.invalid/filebrowser"; }
fbquantum_fetch() { cp -p "$FBQ_BIN" "${FBQ_BIN}.bak" && cp "$FAKE_NEW_BIN" "${FBQ_BIN}.new" && mv -f "${FBQ_BIN}.new" "$FBQ_BIN" && echo "$FAKE_LATEST"; }
FAKE
cat > "${root}/swizzin/sources/functions/utils" << UTILS
log="${work}/upgrade.log"
echo_error() { echo "ERROR: \$*"; }
echo_warn() { echo "WARN: \$*"; }
echo_info() { echo "INFO: \$*"; }
echo_success() { echo "OK: \$*"; }
echo_progress_start() { echo "... \$*"; }
echo_progress_done() { echo "done \$*"; }
echo_log_only() { :; }
_os_arch() { dpkg --print-architecture; }
_get_master_username() { echo "${u}"; }
_get_user_password() { echo "${pass}"; }
UTILS
cat > "${root}/bin/systemctl" << 'SYSTEMCTL'
#!/bin/bash
# stand-in for systemctl: runs fbquantum.service from its unit file, writes everything else to a log
echo "$*" >> "${FAKE_ROOT:?}/systemctl.log"
unit="${FAKE_ROOT}/systemd/fbquantum.service"
val() { sed -n "s/^$1=//p" "$unit" | head -1; }
[[ ${2:-} == fbquantum || ${2:-} == fbquantum.service ]] || exit 0
user="$(val User)"
if [[ $1 == stop || $1 == restart ]]; then
    pkill -TERM -u "$user" -f "${FAKE_ROOT}/opt/filebrowser"
    for _ in $(seq 1 40); do pgrep -u "$user" -f "${FAKE_ROOT}/opt/filebrowser" > /dev/null || break; sleep 0.25; done
    pkill -KILL -u "$user" -f "${FAKE_ROOT}/opt/filebrowser"
fi
if [[ $1 == start || $1 == restart ]]; then
    install -d -o "$user" -m 0711 "${FAKE_ROOT}/run"
    read -ra cmd <<< "$(val ExecStart)"
    cd "$(val WorkingDirectory)" || exit 1
    setsid runuser -u "$user" -g "$user" -G "$(val SupplementaryGroups)" -- "${cmd[@]}" >> "${FAKE_ROOT}/service.log" 2>&1 < /dev/null &
fi
exit 0
SYSTEMCTL
cat > "${root}/bin/nginx" << 'NGINXSTUB'
#!/bin/bash
echo "nginx $*" >> "${FAKE_ROOT:?}/systemctl.log"
exit 0
NGINXSTUB
# a "new version" that writes to its database and then crashes, leaving its -wal behind
cat > "${work}/newbin" << 'NEWBIN'
#!/bin/bash
if [[ ${1:-} == version ]]; then echo "Version : v9.9.9-stable"; exit 0; fi
db="$(dirname "$2")/fbquantum.db"
python3 - "$db" << 'PY'
import os, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("PRAGMA wal_autocheckpoint=0")
c.execute("CREATE TABLE v9_marker(x)")
c.commit()
open(sys.argv[1] + ".v9ran", "w").close()
os._exit(1)
PY
exit 1
NEWBIN
chmod 755 "${root}/bin/systemctl" "${root}/bin/nginx" "${work}/newbin"
cp -p "$FBQ_BIN" "${root}/opt/filebrowser"
touch "${root}/install/.fbquantum.lock"
export FAKE_ROOT="$root" FAKE_NEW_BIN="${work}/newbin"
upgrade() { PATH="${root}/bin:${PATH}" TMPDIR="${root}/tmp" bash "${root}/swizzin/scripts/upgrade/fbquantum.sh" >> "${work}/upgrade.out" 2>&1; }

# a config version 4 setup: socket for www-data, headers trusted from gid 33, no fbquantum-sock group
(
    # shellcheck disable=SC1091
    . "${root}/swizzin/sources/functions/fbquantum"
    PATH="${root}/bin:${PATH}"
    fbquantum_write_config "$u" "$conf"
    fbquantum_write_unit "$u" "$conf"
)
sed -i -e 's/swizzin-fbquantum-config: 5/swizzin-fbquantum-config: 4/' -e "s/socketGroup: \"${FBQ_SOCK_GROUP}\"/socketGroup: \"www-data\"/" \
    -e 's/unixSocketTrustedUIDs: \[[0-9]*\]/unixSocketTrustedGIDs: [33]/' "${conf}/config.yaml"
sed -i "s/^SupplementaryGroups=.*/SupplementaryGroups=www-data/" "${root}/systemd/fbquantum.service"
echo '# version 4' > "${root}/nginx/apps/fbquantum.conf"
groupdel "$FBQ_SOCK_GROUP"
FBQ_SOCK="${root}/run/fbquantum.sock" FBQ_BIN="${root}/opt/filebrowser"
PATH="${root}/bin:${PATH}" systemctl start fbquantum
fbquantum_healthy || { cat "${root}/service.log"; die "the version 4 setup did not start"; }
check "v4: socket group" "$(stat -c '%G' "$FBQ_SOCK")" www-data
check "v4: login" "$(login "$pass")" 200
check "v4: share" "$(share /keep.txt)" 200

FAKE_LATEST="$tag" upgrade || { cat "${work}/upgrade.out"; die "migration 4 -> 5 failed"; }
check "migrated config version" "$(fbquantum_config_version "${conf}/config.yaml")" "$FBQ_CONFIG_VERSION"
check "migrated config: trusted uid" "$(grep -oE 'unixSocketTrusted[A-Za-z]+: \[[0-9]+\]' "${conf}/config.yaml")" "unixSocketTrustedUIDs: [$(id -u "$ngxuser")]"
check "migrated unit: group" "$(grep '^SupplementaryGroups=' "${root}/systemd/fbquantum.service")" "SupplementaryGroups=${FBQ_SOCK_GROUP}"
check "migration made the group, only nginx in it" "$(getent group "$FBQ_SOCK_GROUP" | cut -d: -f4)" "$ngxuser"
check "migrated nginx config" "$(grep -c 'location /fbquantum/' "${root}/nginx/apps/fbquantum.conf")" 1
check "nginx reloaded after the migration" "$(grep -c '^reload nginx$' "${root}/systemctl.log")" 1
check "migrated socket" "$(stat -c '%a %G' "$FBQ_SOCK")" "660 ${FBQ_SOCK_GROUP}"
check "migrated: a user in www-data can't connect" "$(as "$other")" 000
check "migrated: nginx's user can" "$(as "$ngxuser")" 200
check "migrated: same password" "$(login "$pass")" 200
check "migrated: database kept (share)" "$(shared /keep.txt)" 1
check "no rollback copies left behind" "$(find "${root}/tmp" -mindepth 1 | wc -l)" 0

# a new version that breaks: everything goes back, the database exactly as it was
check "share just before the upgrade" "$(share /recent.txt)" 200
echo PLANTED > /tmp/fbquantum.service.pre-upgrade 2> /dev/null || true    # what earlier versions restored
FAKE_LATEST="v9.9.9-stable" upgrade && die "the broken version was not rolled back"
check "the broken version ran (and wrote to its -wal)" "$([[ -f ${conf}/fbquantum.db.v9ran ]] && echo yes)" yes
rm -f "${conf}/fbquantum.db.v9ran" /tmp/fbquantum.service.pre-upgrade
check "binary rolled back" "$(fbquantum_installed_version)" "$tag"
fbquantum_healthy || { cat "${root}/service.log"; die "the rolled back version did not start"; }
check "unit is ours, not a file from /tmp" "$(grep -c PLANTED "${root}/systemd/fbquantum.service" || true)" 0
check "rolled back: the new version's writes are gone" "$(runuser -u "$u" -- python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute("select count(*) from sqlite_master where name=?", ("v9_marker",)).fetchone()[0])' "${conf}/fbquantum.db")" 0
check "rolled back: login" "$(login "$pass")" 200
check "rolled back: recent write kept" "$(shared /recent.txt)" 1
check "rolled back: older data kept" "$(shared /keep.txt)" 1
check "rolled back: config version" "$(fbquantum_config_version "${conf}/config.yaml")" "$FBQ_CONFIG_VERSION"
check "no rollback copies left behind" "$(find "${root}/tmp" -mindepth 1 | wc -l)" 0
[[ $fail == 0 ]] || { echo "--- upgrade output"; cat "${work}/upgrade.out"; }
exit $fail
