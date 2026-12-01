#!/bin/bash
# CI: the bare-IP rule (sources/functions/bare_ip) on swizzin's real default site.
# Without a domain (server_name _) every address is served. With one, domains, loopback and
# private/LAN/CGNAT/ULA/link-local addresses are served and the public IPv4/IPv6 address gets no
# answer. A server with the first, stricter rule is relaxed on the next run; the opt-out file turns
# it off; a second run changes nothing. Needs nginx and openssl.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=$(mktemp -d)
mkdir -p "$t/snippets" "$t/apps" "$t/bin"
blk=$(sed -n '/cat > \/etc\/nginx\/sites-enabled\/default << NGC/,/^NGC/p' scripts/install/nginx.sh | sed '1s#.*#cat << NGC#')
bash -c "$blk" | sed \
    -e "s#/etc/ssl/certs/ssl-cert-snakeoil.pem#$t/c.pem#; s#/etc/ssl/private/ssl-cert-snakeoil.key#$t/k.pem#" \
    -e "s#include snippets/ssl-params.conf;##; s#/etc/nginx/apps/\*.conf#$t/apps/*.conf#" \
    -e "s#listen 80 default_server#listen 127.0.0.1:18081 default_server#; s#listen 443 ssl http2 default_server#listen 127.0.0.1:18443 ssl default_server#" \
    -e '/listen \[::\]/d' \
    > "$t/default"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$t/k.pem" -out "$t/c.pem" -days 1 -subj /CN=test 2> /dev/null
echo 'location /x { return 200 "app\n"; }' > "$t/apps/x.conf"
printf 'pid %s/pid; error_log %s/err.log;\nevents {}\nhttp { access_log off; include %s/default; }\n' "$t" "$t" "$t" > "$t/nginx.conf"
printf '#!/bin/bash\n[[ $1 == -t ]] && exec /usr/sbin/nginx -t -q -c %s/nginx.conf\nexit 0\n' "$t" > "$t/bin/nginx"
printf '#!/bin/bash\n/usr/sbin/nginx -c %s/nginx.conf -s reload 2> /dev/null || true\n' "$t" > "$t/bin/systemctl"
chmod +x "$t/bin/nginx" "$t/bin/systemctl"
export PATH="$t/bin:$PATH"
echo_info() { echo "$*"; }
echo_warn() { echo "WARN $*"; }
# shellcheck source=sources/functions/bare_ip
. sources/functions/bare_ip
BARE_IP_SNIPPET=$t/snippets/swizzin-no-bare-ip.conf
BARE_IP_ALLOW=$t/snippets/swizzin-bare-ip.allow
BARE_IP_SITE=$t/default
BARE_IP_INCLUDE="include ${BARE_IP_SNIPPET};"

/usr/sbin/nginx -c "$t/nginx.conf"
sleep 0.5
stop() { /usr/sbin/nginx -c "$t/nginx.conf" -s stop 2> /dev/null || true; }
expect() { # host scheme+port want
    local got
    got=$(curl -sk -o /dev/null -w '%{http_code}' -H "Host: $1" "$2/x" || true)
    [[ $got == "$3" ]] || { echo "::error::Host $1 on $2 gave $got, expected $3"; stop; exit 1; }
    echo "ok: $1 $2 -> $got"
}
S=https://127.0.0.1:18443
P=http://127.0.0.1:18081
lan='127.0.0.1 [::1] 10.1.2.3 172.16.0.1 172.31.255.9 192.168.1.10 100.64.0.1 100.101.102.103 100.127.255.1 169.254.1.1 [fd12:3456:789a::1] [fc00::5] [fe80::1] [febf::2]'
public='203.0.113.7 203.0.113.7:443 8.8.8.8 172.32.0.1 172.15.0.1 100.128.0.1 100.63.0.1 11.0.0.1 192.169.0.1 [2001:db8::7] [2001:db8::7]:443 [fc::1] [fec0::1]'

# 1. a fresh install: server_name _ (no domain). The server is reached by its IP, so nothing is blocked,
#    but the include is in place for when a domain is set up.
bare_ip_apply
[[ $(grep -c "swizzin-no-bare-ip" "$t/default") == 2 ]] || { echo "::error::include not added to both server blocks"; stop; exit 1; }
grep -q 'return 444' "$BARE_IP_SNIPPET" && { echo "::error::no-domain site got the blocking rule"; stop; exit 1; }
before=$(md5sum "$t/default" "$BARE_IP_SNIPPET")
bare_ip_apply
[[ $before == "$(md5sum "$t/default" "$BARE_IP_SNIPPET")" ]] || { echo "::error::second run changed the files"; stop; exit 1; }
sleep 1
for h in example.com 203.0.113.7 203.0.113.7:443 '[2001:db8::7]' 192.168.1.10; do expect "$h" $S 200; done
expect 203.0.113.7 $P 301

# 2. a server that got the first version of the rule (every non-loopback IP closed, even without a
#    domain): the next box update relaxes it
old_rule='if ($host ~* "^(?:(?!127\.)[0-9]{1,3}(?:\.[0-9]{1,3}){3}|\[(?!::1\])[0-9a-f:.]+\])$") { return 444; }'
printf '# managed by swizzin\n%s\n' "$old_rule" > "$BARE_IP_SNIPPET"
/usr/sbin/nginx -c "$t/nginx.conf" -s reload
sleep 1
expect 192.168.1.10 $S 000 # the old rule, as it was
bare_ip_apply
sleep 1
for h in 203.0.113.7 192.168.1.10 '[2001:db8::7]'; do expect "$h" $S 200; done

# 3. a default site after swizzin's Let's Encrypt setup (server_name is the domain), with the old rule
#    and the include in only one block: the public IP is closed, LAN/CGNAT/ULA/link-local still served
sed -i -E "s|^\s*server_name\s+[^;]+;|  server_name example.com;|" "$t/default"
grep -vF "$BARE_IP_INCLUDE" "$t/default" > "$t/le" && cat "$t/le" > "$t/default"
sed -i "0,/server_name example.com;/s||server_name example.com;\n  ${BARE_IP_INCLUDE}|" "$t/default"
printf '# managed by swizzin\n%s\n' "$old_rule" > "$BARE_IP_SNIPPET"
bare_ip_apply
sleep 1
[[ $(grep -c "swizzin-no-bare-ip" "$t/default") == 2 ]] || { echo "::error::Let's Encrypt style site: include count $(grep -c swizzin-no-bare-ip "$t/default")"; cat "$t/default"; stop; exit 1; }
grep -q 'return 444' "$BARE_IP_SNIPPET" || { echo "::error::domain site didn't get the rule"; stop; exit 1; }
for h in example.com other.example.net example.com:443 127.0.0.1:18443 $lan; do expect "$h" $S 200; done
for h in $public; do expect "$h" $S 000; done
expect example.com $P 301
expect 192.168.1.10 $P 301
expect 203.0.113.7 $P 000
before=$(md5sum "$t/default" "$BARE_IP_SNIPPET")
bare_ip_apply
[[ $before == "$(md5sum "$t/default" "$BARE_IP_SNIPPET")" ]] || { echo "::error::second run changed the files (domain)"; stop; exit 1; }

# 4. an IP address or localhost as server_name is not a domain
sed -i -E "s|^\s*server_name\s+[^;]+;|  server_name 203.0.113.7 [2001:db8::7] localhost _;|" "$t/default"
bare_ip_has_domain "$t/default" && { echo "::error::IP/localhost server_name counted as a domain"; stop; exit 1; }
sed -i -E "s|^\s*server_name\s+[^;]+;|  server_name _ *.example.com;|" "$t/default"
bare_ip_has_domain "$t/default" || { echo "::error::wildcard domain not counted as a domain"; stop; exit 1; }
sed -i -E "s|^\s*server_name\s+[^;]+;|  server_name example.com;|" "$t/default"

# 5. the opt-out
touch "$BARE_IP_ALLOW"
bare_ip_apply
sleep 1 # reload is asynchronous
expect 203.0.113.7 $S 200
stop
echo "bare-IP rule ok"
