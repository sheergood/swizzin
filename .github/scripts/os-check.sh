#!/bin/bash
# Runs INSIDE a throwaway Debian container with systemd (see .github/workflows/os-check.yml): a
# fresh swizzin install from this checkout, then each app one by one, then `box update`, then a
# check that every service the apps created runs and that their pages answer through nginx.
# Every step is recorded, failed ones too, so one broken app doesn't hide the others. Writes
# /root/os-check.md (a table) and keeps all logs in /root/os-check-logs.
#
# env: APPS (space separated, in install order), ALLOW_RELEASE=yes (add this Debian release to
#      swizzin's supported list in this copy only, for releases the fork doesn't support yet)
set -uo pipefail
export DEBIAN_FRONTEND=noninteractive
release=$(. /etc/os-release && echo "$VERSION_CODENAME")
src=/root/swizzin
out=/root/os-check.md
logs=/root/os-check-logs
user=ci
pass='Ci-Pass-1234567890'
failed=0
apps=${APPS:-autobrr deluge filebrowser fbquantum jellyfin prowlarr qbittorrent radarr sonarr letsencrypt}
# answers the installers would otherwise ask for
export QBITTORRENT_VERSION=latest DELUGE_VERSION=2.1.x RTORRENT_VERSION=0.15.5 TRANSMISSION_VERSION=Repo SKIPCRACKLIB=true
# Let's Encrypt: a name with no public DNS, kept out of the default site, plain HTTP check
export LE_HOSTNAME=os-check.example LE_DEFAULTCONF=no LE_BOOL_CF=no

row() { # step result seconds note   (➖ = not checkable here, doesn't count as a failure)
    printf '| %s | %s | %s | %s |\n' "$1" "$2" "$3" "$4" >> "$out"
    [[ $2 == "✅" || $2 == "➖" ]] || failed=1
}
clean() { sed 's/\x1b\[[0-9;]*m//g; s/\x1b(B//g; s/|/\\|/g' | tr -s ' \t' ' ' | cut -c1-170; }
tailnote() { # last useful error line of a log, for the table
    grep -aE "ERROR|Error|error:|failed|Failed|not supported|No such|E: |Unable to" "$1" 2> /dev/null | tail -n1 | clean
}
step() { # name command... -> rc; output in $logs/<name>.log, duration in .secs
    local name=$1 t0 rc log
    shift
    log="$logs/${name// /_}.log"
    t0=$(date +%s)
    timeout 60m "$@" > "$log" 2>&1 < /dev/null
    rc=$?
    echo "$(($(date +%s) - t0))" > "$log.secs"
    return $rc
}
unitfiles() { systemctl list-unit-files --type=service --no-legend --plain 2> /dev/null | awk '{print $1}' | sort; }

mkdir -p "$logs"
{
    echo "### Debian ${release} ($(. /etc/os-release && echo "$VERSION_ID")), $(uname -m)"
    echo
    echo "| Step | Result | Time (s) | Note |"
    echo "|---|---|---|---|"
} > "$out"

if [[ ${ALLOW_RELEASE:-no} == yes ]] && ! grep -q "|${release})" "$src/setup.sh"; then
    sed -i "s/\^(focal|bullseye|jammy|bookworm|noble)\\$/^(focal|bullseye|jammy|bookworm|noble|${release})\$/" "$src/setup.sh"
    sed -i "s/\"focal\" | \"bullseye\" | \"jammy\" | \"bookworm\" | \"noble\")/\"focal\" | \"bullseye\" | \"jammy\" | \"bookworm\" | \"noble\" | \"${release}\")/" "$src/scripts/box"
    row "allow ${release} in this test copy" "✅" 0 "installer and box release lists"
fi

# --- 1. base install: nginx + panel through the real installer
step "setup nginx panel" bash "$src/setup.sh" --local --unattend --skip-cracklib --user "$user" --pass "$pass" nginx panel
rc=$?
secs=$(cat "$logs/setup_nginx_panel.log.secs")
if [[ $rc -eq 0 && -f /install/.nginx.lock && -f /install/.panel.lock ]]; then
    row "install: swizzin + nginx + panel" "✅" "$secs" ""
else
    row "install: swizzin + nginx + panel" "❌" "$secs" "exit ${rc}: $(tailnote "$logs/setup_nginx_panel.log") $(tailnote /root/logs/swizzin.log)"
    exit 1 # nothing else can be tested without the base
fi
box=/etc/swizzin/scripts/box
declare -A app_units=([nginx]=nginx [panel]=panel)

# GitHub API calls (autobrr, Filebrowser, qui... look up their latest release there) get the job's
# read-only token, so the shared anonymous limit can't fail the installs. Test machine only: curl is
# wrapped, and the token goes to api.github.com and nowhere else.
if [[ -n ${GH_TOKEN:-} && -x /usr/bin/curl && ! -e /usr/bin/curl.real ]]; then
    install -m 600 /dev/null /root/.gh-token
    printf '%s' "$GH_TOKEN" > /root/.gh-token
    mv /usr/bin/curl /usr/bin/curl.real
    cat > /usr/bin/curl << 'EOCURL'
#!/bin/bash
tok=$(cat /root/.gh-token 2> /dev/null)
if [[ -n $tok ]]; then
    for a in "$@"; do
        if [[ $a == https://api.github.com/* ]]; then exec /usr/bin/curl.real -H "Authorization: Bearer ${tok}" "$@"; fi
    done
fi
exec /usr/bin/curl.real "$@"
EOCURL
    chmod 755 /usr/bin/curl
fi
unset GH_TOKEN

# --- 2. each app on its own; remember which services it created
for app in $apps; do
    before=$(unitfiles)
    step "install $app" bash "$box" install "$app"
    rc=$?
    secs=$(cat "$logs/install_${app}.log.secs")
    units=""
    for uf in $(comm -13 <(echo "$before") <(unitfiles)); do
        base=${uf%.service}
        if [[ $base == *@ ]]; then
            if systemctl is-enabled -q "${base}${user}" 2> /dev/null; then units+=" ${base}${user}"; fi
        elif systemctl is-enabled -q "$base" 2> /dev/null; then
            units+=" $base"
        fi
    done
    app_units[$app]=${units# }
    if [[ $app == letsencrypt ]]; then
        # issuing needs a public domain; everything before it must work, and nginx must survive
        log="$logs/install_letsencrypt.log"
        if [[ -x /root/.acme.sh/acme.sh ]] && grep -q "Certificate could not be issued" "$log" &&
            ! grep -qE "Could not upgrade acme.sh|set default certificate authority" "$log" && systemctl is-active -q nginx && nginx -t > /dev/null 2>&1; then
            row "install: letsencrypt" "➖" "$secs" "acme.sh $(/root/.acme.sh/acme.sh --version 2> /dev/null | tail -n1) set up; issuing a certificate needs a public domain; nginx fine after the failed issue"
        elif [[ $rc -eq 0 && -f /install/.letsencrypt.lock ]]; then
            row "install: letsencrypt" "✅" "$secs" ""
        else
            row "install: letsencrypt" "❌" "$secs" "exit ${rc}: $(tailnote "$log")"
        fi
        continue
    fi
    if [[ $rc -eq 0 && -f /install/.${app}.lock ]]; then
        row "install: $app" "✅" "$secs" "${units:+services:$units}"
    else
        note=$(tailnote "$logs/install_${app}.log")
        [[ -n $note ]] || note=$(tailnote /root/logs/swizzin.log)
        [[ $rc -eq 124 ]] && note="timed out after 60 min. $note"
        row "install: $app" "❌" "$secs" "exit ${rc}: ${note}"
    fi
done

# --- 3. box update (no git pull here: this checkout is the code under test)
# A server set up before Plex retired its old apt repository still points at it, and then every
# apt update fails. Put that old entry back to check box update moves it (as on real servers).
if [[ -f /install/.plex.lock ]]; then
    rm -f /etc/apt/sources.list.d/plex*.list
    echo "deb [signed-by=/usr/share/keyrings/plex-archive-keyring.gpg] https://downloads.plex.tv/repo/deb public main" > /etc/apt/sources.list.d/plexmediaserver.list
fi
step "box update" bash "$box" update
rc=$?
secs=$(cat "$logs/box_update.log.secs")
if [[ $rc -eq 0 ]]; then
    row "box update" "✅" "$secs" ""
    if [[ -f /install/.plex.lock ]]; then
        if grep -rqs 'downloads.plex.tv/repo/deb' /etc/apt/sources.list.d/ || ! grep -rqs 'repo.plex.tv/deb' /etc/apt/sources.list.d/; then
            row "box update moved Plex to its new apt repository" "❌" "" "$(cat /etc/apt/sources.list.d/plex* 2> /dev/null | tr '\n' ' ' | clean)"
        else
            row "box update moved Plex to its new apt repository" "✅" "" ""
        fi
    fi
else
    row "box update" "❌" "$secs" "exit ${rc}: $(tailnote "$logs/box_update.log")"
fi

# --- 4. is everything running and answering?
sleep 30
for app in nginx panel $apps; do
    if [[ -z ${app_units[$app]:-} ]]; then
        if [[ $app == plex ]] && dpkg-query -W -f='${db:Status-Status}' plexmediaserver 2> /dev/null | grep -q '^installed' &&
            ! systemctl cat plexmediaserver > /dev/null 2>&1; then
            # Plex's package doesn't create its service inside containers ("Docker detected")
            row "running: plexmediaserver" "➖" "" "not checkable in a container; package $(dpkg-query -W -f='${Version}' plexmediaserver) installed"
        fi
        continue
    fi
    for u in ${app_units[$app]}; do
        if systemctl is-active -q "$u"; then
            row "running: $u" "✅" "" ""
        else
            row "running: $u" "❌" "" "$(systemctl is-active "$u" 2>&1); $(journalctl -u "$u" -n 3 --no-pager 2> /dev/null | tail -n1 | clean)"
            {
                systemctl status "$u" --no-pager -l 2>&1 | head -n 30
                journalctl -u "$u" -n 80 --no-pager 2>&1
                # 203/EXEC means the program in ExecStart isn't there: show where the package put it
                exe=$(systemctl show -p ExecStart "$u" 2> /dev/null | grep -oP 'path=\K[^ ;]+' | head -n1)
                echo "--- ExecStart program: ${exe:-?}"
                [[ -n $exe ]] && ls -l "$exe" 2>&1
                pkg=$(dpkg -S "$(basename "${exe:-none}")" 2> /dev/null | head -n3)
                echo "--- packages with that name: ${pkg:-none}"
                for p in $(dpkg-query -W -f='${Package}\n' 2> /dev/null | grep -E "^(deluge|python3-deluge)"); do
                    echo "--- files of $p (bin)"
                    dpkg -L "$p" 2> /dev/null | grep -E '/bin/|dist-packages/deluge/?$|site-packages/deluge/?$' | head -n 20
                done
            } > "$logs/zz_journal_${u}.log"
        fi
    done
done
# fail2ban: running, with swizzin's web jails
if systemctl is-active -q fail2ban; then
    jails=$(fail2ban-client status 2> /dev/null | grep -oP 'Jail list:\s*\K.*')
    missing=""
    for j in swizzin-panel swizzin-nginx-auth swizzin-filebrowser swizzin-scan; do
        [[ $jails == *"$j"* ]] || missing+=" $j"
    done
    if [[ -z $missing ]]; then
        row "fail2ban with swizzin's web jails" "✅" "" "jails: ${jails}"
    else
        row "fail2ban with swizzin's web jails" "❌" "" "missing:${missing}; running: ${jails}"
    fi
else
    row "fail2ban with swizzin's web jails" "❌" "" "fail2ban $(systemctl is-active fail2ban 2>&1); $(journalctl -u fail2ban -n 2 --no-pager 2> /dev/null | tail -n1 | clean)"
    journalctl -u fail2ban -n 60 --no-pager > "$logs/zz_journal_fail2ban.log" 2>&1
fi
code=$(curl -s -o /dev/null -m 10 -w '%{http_code}' http://127.0.0.1:8333/login)
[[ $code == 200 ]] && row "panel answers (127.0.0.1:8333/login)" "✅" "" "HTTP $code" || row "panel answers (127.0.0.1:8333/login)" "❌" "" "HTTP $code"
# every app with an nginx config: its page must answer (2xx-4xx; 5xx or nothing = broken)
for conf in /etc/nginx/apps/*.conf; do
    [[ -f $conf && $(basename "$conf") != panel.conf ]] || continue
    path=$(grep -oP '^\s*location\s+(\^~\s+|=\s+)?\K/[A-Za-z0-9_.-]+' "$conf" | head -n1)
    [[ -n $path ]] || continue
    code=$(curl -sk -o /dev/null -m 20 -w '%{http_code}' -u "${user}:${pass}" -H "Host: os-check.example" "https://127.0.0.1${path}/")
    case $code in
        2?? | 3?? | 4??) row "through nginx: ${path}" "✅" "" "HTTP $code" ;;
        *) row "through nginx: ${path}" "❌" "" "HTTP $code ($(basename "$conf"))" ;;
    esac
done
code=$(curl -sk -o /dev/null -m 10 -w '%{http_code}' -u "${user}:${pass}" -H "Host: os-check.example" https://127.0.0.1/)
[[ $code == 200 ]] && row "through nginx: / (panel)" "✅" "" "HTTP $code" || row "through nginx: / (panel)" "❌" "" "HTTP $code"
# --- 5. the panel's upgrade jobs on real apps: copy, upgrade, rollback, hold (panel-upgrade-run)
L() { python3 -I /etc/swizzin/scripts/panel-upgrade-lib "$@"; }
jobstate() { python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d['state'], '|', d['message'])" "/var/lib/swizzin/upgrades/$1.json" 2> /dev/null; }
lasthist() { python3 -c "import json,sys; e=json.load(open(sys.argv[1]))['entries'][0]; print(e['app'], e['action'], e['result'], e.get('from'), e.get('to'), '|', e.get('message'))" /var/lib/swizzin/upgrades/history.json 2> /dev/null; }
python3 /etc/swizzin/scripts/panel-host-collect > "$logs/panel-host-collect.log" 2>&1 || true
step "update check" python3 /etc/swizzin/scripts/panel-updates-check || true
if [[ -f /install/.autobrr.lock ]]; then
    # put the previous autobrr release in place, so the panel has a real upgrade to make (an upgrade that
    # installs the same version again is recorded as unchanged and keeps no new copy)
    t0=$(date +%s)
    case "$(dpkg --print-architecture)" in arm64) abarch=arm64 ;; armhf) abarch=armv6 ;; *) abarch=x86_64 ;; esac
    oldurl=$(curl -s -m 20 ${GH_TOKEN:+-H "Authorization: Bearer $GH_TOKEN"} "https://api.github.com/repos/autobrr/autobrr/releases?per_page=10" | python3 -c "
import json, sys
rel = [r for r in json.load(sys.stdin) if not r.get('prerelease') and not r.get('draft')]
urls = [a['browser_download_url'] for a in (rel[1]['assets'] if len(rel) > 1 else [])
        if a['name'].endswith('linux_' + sys.argv[1] + '.tar.gz')]
print(urls[0] if urls else '')" "$abarch" 2> /dev/null)
    abold=$(mktemp -d)
    if [[ -n $oldurl ]] && curl -sfL -m 300 "$oldurl" -o "$abold/a.tar.gz" && tar -xzf "$abold/a.tar.gz" -C "$abold" &&
        abbin=$(find "$abold" -type f -name autobrr | head -n1) && [[ -n $abbin ]]; then
        systemctl stop "autobrr@${user}"
        install -m 755 "$abbin" /usr/bin/autobrr
        abctl=$(find "$abold" -type f -name autobrrctl | head -n1)
        [[ -n $abctl ]] && install -m 755 "$abctl" /usr/bin/autobrrctl
        rm -f "/home/${user}/.config/autobrr/autobrr.db"*   # an older version can't open a newer database
        systemctl start "autobrr@${user}"
        sleep 3
        python3 /etc/swizzin/scripts/panel-updates-check > /dev/null 2>&1 || true
    else
        row "panel: put the previous autobrr in place" "➖" "" "couldn't download or unpack it (${oldurl:-no release found}); the upgrade below has nothing newer to install"
    fi
    rm -rf "$abold"
    step "panel upgrade autobrr" bash /etc/swizzin/scripts/panel-upgrade-run autobrr --by "$user"
    st=$(jobstate autobrr)
    if [[ $st == done* ]] && grep -q '"autobrr"' /var/lib/swizzin/upgrades/rollback.json 2> /dev/null; then
        row "panel: upgrade autobrr (copy kept for rollback)" "✅" "$(($(date +%s) - t0))" "$(lasthist)"
    else
        row "panel: upgrade autobrr (copy kept for rollback)" "❌" "$(($(date +%s) - t0))" "${st:-no state}; $(tail -n2 /var/lib/swizzin/upgrades/autobrr.log | tr '\n' ' ' | clean)"
    fi
    t0=$(date +%s)
    step "panel rollback autobrr" bash /etc/swizzin/scripts/panel-upgrade-run --rollback autobrr --by "$user"
    st=$(jobstate autobrr)
    if [[ $st == done* ]] && systemctl is-active -q "autobrr@${user}" && [[ $(L held autobrr) != "" ]]; then
        row "panel: roll back autobrr (running, held)" "✅" "$(($(date +%s) - t0))" "$(lasthist)"
    else
        row "panel: roll back autobrr (running, held)" "❌" "$(($(date +%s) - t0))" "${st:-no state}; $(systemctl is-active "autobrr@${user}"); $(tail -n3 /var/lib/swizzin/upgrades/autobrr.log | tr '\n' ' ' | clean)"
    fi
    L release autobrr > /dev/null 2>&1 || true
fi
if [[ -f /install/.jellyfin.lock ]]; then
    # the package copy (apt-get download) and the database copy as the jellyfin user, put back for real
    t0=$(date +%s)
    systemctl stop jellyfin
    note=""
    L snap-save jellyfin new > "$logs/panel_copy_jellyfin.log" 2>&1 && L snap-restore jellyfin new >> "$logs/panel_copy_jellyfin.log" 2>&1 || note="copy or restore failed: $(tail -n2 "$logs/panel_copy_jellyfin.log" | tr '\n' ' ' | clean)"
    systemctl start jellyfin
    sleep 10
    systemctl is-active -q jellyfin || note="${note} jellyfin didn't start after the restore"
    L snap-drop jellyfin new > /dev/null 2>&1
    [[ -z $note ]] && row "panel: copy + restore jellyfin (packages + databases)" "✅" "$(($(date +%s) - t0))" "$(grep -c '^' "$logs/panel_copy_jellyfin.log") log lines" ||
        row "panel: copy + restore jellyfin (packages + databases)" "❌" "$(($(date +%s) - t0))" "$note"
fi
if [[ -f /install/.prowlarr.lock ]]; then
    # put an older Prowlarr in place, let the panel update it with Prowlarr's own updater, then roll back
    t0=$(date +%s)
    key=$(grep -oP '(?<=<ApiKey>)[^<]+' "/home/${user}/.config/Prowlarr/config.xml" 2> /dev/null)
    port=$(grep -oP '(?<=<Port>)[^<]+' "/home/${user}/.config/Prowlarr/config.xml" 2> /dev/null)
    base=$(grep -oP '(?<=<UrlBase>)[^<]+' "/home/${user}/.config/Prowlarr/config.xml" 2> /dev/null)
    api="http://127.0.0.1:${port:-9696}${base:+/${base#/}}/api/v1"
    ver() { curl -s -m 5 -H "X-Api-Key: $key" "$api/system/status" | python3 -c "import json,sys; print(json.load(sys.stdin)['version'])" 2> /dev/null; }
    cur=$(ver)
    older=$(curl -s -m 20 -H "X-Api-Key: $key" "$api/update" | python3 -c "
import json, re, sys
cur = tuple(int(x) for x in re.findall(r'\d+', sys.argv[1])[:4])
ups = [u for u in json.load(sys.stdin) if u.get('url') and tuple(int(x) for x in re.findall(r'\d+', u.get('version', ''))[:4]) < cur]
ups.sort(key=lambda u: tuple(int(x) for x in re.findall(r'\d+', u['version'])[:4]), reverse=True)
# two steps back when there is one: the newest release can be ahead of what the updater offers for a day
pick = ups[1] if len(ups) > 1 and ups[1]['version'].split('.')[0] == sys.argv[1].split('.')[0] else (ups[0] if ups else None)
print(pick['version'], pick['url']) if pick else None" "$cur" 2> /dev/null)
    if [[ -z $cur || -z $older ]]; then
        row "panel: Prowlarr update + rollback" "➖" "" "no older Prowlarr offered by its update list (installed ${cur:-?})"
    else
        oldver=${older%% *} oldurl=${older#* }
        systemctl stop prowlarr
        if curl -sfL -m 300 "$oldurl" -o /tmp/prowlarr-old.tar.gz && rm -rf /opt/Prowlarr && tar -xzf /tmp/prowlarr-old.tar.gz -C /opt; then
            chown -R "${user}:" /opt/Prowlarr
            rm -f "/home/${user}/.config/Prowlarr/prowlarr.db"*   # an older version can't open a newer database
            systemctl start prowlarr
            for _ in $(seq 1 60); do [[ -n $(ver) ]] && break; sleep 3; done
            python3 /etc/swizzin/scripts/panel-updates-check > /dev/null 2>&1 || true
            step "panel upgrade prowlarr" bash /etc/swizzin/scripts/panel-upgrade-run prowlarr --by "$user"
            st=$(jobstate prowlarr) after=$(ver)
            if [[ $st == done* && -n $after && $after != "$oldver" ]] && grep -q '"prowlarr"' /var/lib/swizzin/upgrades/rollback.json; then
                row "panel: update Prowlarr ${oldver} with its own updater" "✅" "$(($(date +%s) - t0))" "$(lasthist)"
                t0=$(date +%s)
                step "panel rollback prowlarr" bash /etc/swizzin/scripts/panel-upgrade-run --rollback prowlarr --by "$user"
                st=$(jobstate prowlarr) back=$(ver)
                if [[ $st == done* && $back == "$oldver" ]]; then
                    row "panel: roll Prowlarr back to ${oldver} (running, held)" "✅" "$(($(date +%s) - t0))" "$(lasthist)"
                else
                    row "panel: roll Prowlarr back to ${oldver} (running, held)" "❌" "$(($(date +%s) - t0))" "${st:-no state}; answers ${back:-nothing}; $(tail -n3 /var/lib/swizzin/upgrades/prowlarr.log | tr '\n' ' ' | clean)"
                fi
            else
                row "panel: update Prowlarr ${oldver} with its own updater" "❌" "$(($(date +%s) - t0))" "${st:-no state}; answers ${after:-nothing}; $(tail -n3 /var/lib/swizzin/upgrades/prowlarr.log | tr '\n' ' ' | clean)"
            fi
        else
            row "panel: Prowlarr update + rollback" "➖" "" "couldn't download Prowlarr ${oldver}"
            systemctl start prowlarr
        fi
    fi
fi
cp -r /var/lib/swizzin/upgrades/*.log /var/lib/swizzin/upgrades/history.json "$logs/" 2> /dev/null || true
# --- 6. disk history + "what's using the disk" (swizzin-disk.timer): the sums must match df exactly
t0=$(date +%s)
# a container's / is an overlay, which the panel doesn't list: point the scan at it explicitly
if systemctl is-enabled -q swizzin-disk.timer 2> /dev/null && step "disk scan" env SWZ_DISK_MOUNTS=/ python3 /etc/swizzin/scripts/panel-disk-collect --scan; then
    note=$(python3 - << 'EOPY' 2>&1
import json, os, stat
u = json.load(open("/var/lib/swizzin/disk-usage.json"))
h = json.load(open("/var/lib/swizzin/disk-history.json"))
r = u["mounts"]["/"]
st = os.statvfs("/")
cats = sum(c["bytes"] for c in r["cats"])
problems = []
if cats + r["other"] != r["used"]:
    problems.append("categories %d + other %d != used %d" % (cats, r["other"], r["used"]))
if abs(r["used"] - (st.f_blocks - st.f_bfree) * st.f_frsize) > 2 * 1024 ** 3:
    problems.append("used differs from df by over 2 GiB")
if r["over"]:
    problems.append("du counted more than df")
# folders nothing else is inside of must match a du of their own, to the KiB
import subprocess
def alone(*paths):
    out = subprocess.run(["du", "-sxkc", "--"] + [x for x in paths if os.path.isdir(x)], stdout=subprocess.PIPE, universal_newlines=True).stdout
    return int(out.strip().splitlines()[-1].split()[0]) * 1024 if out.strip() else 0
by = {c["key"]: c["bytes"] for c in r["cats"]}
for key, paths in (("logs", ["/var/log"]), ("mediadata", ["/var/lib/jellyfin", "/var/cache/jellyfin", "/var/lib/plexmediaserver"])):
    want = alone(*paths)
    if want and abs(by.get(key, 0) - want) > 64 * 1024 * 1024:
        problems.append("%s %d != du %d" % (key, by.get(key, 0), want))
for key in (["downloads"] if os.path.isdir("/home/ci/torrents") else []) + ["apps", "system", "logs"]:
    if not by.get(key):
        problems.append("no " + key)
if not h["mounts"].get("/"):
    problems.append("no history sample")
for f in ("/var/lib/swizzin/disk-usage.json", "/var/lib/swizzin/disk-history.json"):
    if stat.S_IMODE(os.stat(f).st_mode) != 0o640:
        problems.append(f + " not 0640")
G = 1024 ** 3
print("; ".join(problems) if problems else "took %ss; %s; other %.1f GiB" % (
    u["took"], ", ".join("%s %.1f GiB" % (c["key"], c["bytes"] / G) for c in r["cats"]), r["other"] / G))
EOPY
)
    if [[ $note == took* ]]; then row "disk usage scan (sums match df)" "✅" "$(($(date +%s) - t0))" "$(echo "$note" | clean)"; else
        row "disk usage scan (sums match df)" "❌" "$(($(date +%s) - t0))" "$(echo "$note" | tail -n2 | tr '\n' ' ' | clean)"
    fi
else
    row "disk usage scan (sums match df)" "❌" "$(($(date +%s) - t0))" "timer $(systemctl is-enabled swizzin-disk.timer 2>&1); $(tail -n3 "$logs/disk_scan.log" 2> /dev/null | tr '\n' ' ' | clean)"
fi

# --- 7. temperature history (swizzin-sensors.timer): collector runs as root, the panel user can read the files,
#        a container loads no drivers, the panel's API answers from them
t0=$(date +%s)
if systemctl is-enabled -q swizzin-sensors.timer 2> /dev/null && step "sensors" python3 /etc/swizzin/scripts/panel-sensors-collect; then
    note=$(python3 - << 'EOPY' 2>&1
import grp, json, os, stat, subprocess
problems = []
base = "/var/lib/swizzin/sensors"
cur = json.load(open(base + "/current.json"))
for f in ("current.json", "recent.jsonl"):
    st = os.stat(os.path.join(base, f))
    if stat.S_IMODE(st.st_mode) != 0o640 or st.st_gid != grp.getgrnam("swizzin").gr_gid:
        problems.append(f + " not 0640 root:swizzin")
r = subprocess.run(["sudo", "-u", "swizzin", "cat", base + "/current.json"], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
if r.returncode:
    problems.append("panel user can't read current.json")
virt = subprocess.run(["systemd-detect-virt"], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()
if virt not in ("", "none") and os.path.exists("/etc/modules-load.d/swizzin-sensors.conf"):
    problems.append("drivers listed inside " + virt)
api = subprocess.run(["sudo", "-u", "swizzin", "/opt/.venv/swizzin/bin/python3", "-c",
                      "import sys; sys.path.insert(0, '/opt/swizzin'); import core.temps as t, json; print(json.dumps(t.get('1h')))"],
                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
if api.returncode:
    problems.append("panel temps: " + (api.stderr.strip().splitlines() or ["failed"])[-1][:80])
elif not json.loads(api.stdout).get("available"):
    problems.append("panel says no collector")
print("; ".join(problems) if problems else "%d sensors (%s), %s" % (len(cur["sensors"]),
      ", ".join(sorted({s["group"] for s in cur["sensors"]})) or "none in a container", virt or "bare metal"))
EOPY
)
    if [[ $note == *sensors* && $note != *"not 0640"* && $note != *"can't"* && $note != *"panel "* && $note != *"drivers listed"* ]]; then
        row "temperature history (collector + panel)" "✅" "$(($(date +%s) - t0))" "$(echo "$note" | clean)"
    else
        row "temperature history (collector + panel)" "❌" "$(($(date +%s) - t0))" "$(echo "$note" | tail -n2 | tr '\n' ' ' | clean)"
    fi
else
    row "temperature history (collector + panel)" "❌" "$(($(date +%s) - t0))" "timer $(systemctl is-enabled swizzin-sensors.timer 2>&1); $(tail -n3 "$logs/sensors.log" 2> /dev/null | tr '\n' ' ' | clean)"
fi

# --- 8. installs and removals from the panel (panel-box): a removal keeps the app's settings, a new install
# gets them back, a cancelled install recovers, and nothing else may start meanwhile
PB() { python3 -I /etc/swizzin/scripts/panel-box "$@"; }
boxjob() { # job id -> waits for it to end; prints "state | note"
    local f=/var/lib/swizzin/box/jobs/$1.json n=0
    while ((n < 1800)); do
        st=$(python3 -c "import json,sys; d=json.load(open(sys.argv[1])); print(d['state'], '|', d.get('note') or '')" "$f" 2> /dev/null)
        [[ $st == done* || $st == failed* || $st == cancelled* ]] && break
        sleep 1
        n=$((n + 1))
    done
    echo "${st:-no state}"
}
boxlog() { tail -n3 "/var/lib/swizzin/box/jobs/$1.log" 2> /dev/null | tr '\n' ' ' | clean; }
t0=$(date +%s)
if systemctl is-enabled -q swizzin-box.timer 2> /dev/null && [[ -d /var/lib/swizzin/box/copies ]]; then
    row "panel installs: set up (state folder, daily clean-up of kept settings)" "✅" 0 ""
else
    row "panel installs: set up (state folder, daily clean-up of kept settings)" "❌" 0 "timer $(systemctl is-enabled swizzin-box.timer 2>&1)"
fi
if [[ -f /install/.prowlarr.lock ]]; then
    pcfg=$(find /home/*/.config/Prowlarr -maxdepth 0 -type d 2> /dev/null | head -n1)
    echo "kept by os-check" > "$pcfg/os-check-marker"
    t0=$(date +%s)
    jid=$(PB remove prowlarr --by "$user" 2>&1)
    busyrc=0
    PB install jackett > /dev/null 2>&1 || busyrc=$?
    st=$(boxjob "$jid")
    kept=$(find /var/lib/swizzin/box/kept/"$jid" /home/.swizzin-removed/"$jid" -name os-check-marker 2> /dev/null | head -n1)
    if [[ $st == done* && ! -f /install/.prowlarr.lock && ! -e $pcfg/os-check-marker && -n $kept && $busyrc == 4 ]]; then
        row "panel: remove prowlarr (settings kept, purge question answered)" "✅" "$(($(date +%s) - t0))" "$kept"
    else
        row "panel: remove prowlarr (settings kept, purge question answered)" "❌" "$(($(date +%s) - t0))" "${st}; kept=${kept:-none}; busy rc=${busyrc}; $(boxlog "$jid")"
    fi
    t0=$(date +%s)
    jid2=$(PB install prowlarr --by "$user" 2>&1)
    st=$(boxjob "$jid2")
    if [[ $st == done* && -f /install/.prowlarr.lock ]]; then
        row "panel: install prowlarr again" "✅" "$(($(date +%s) - t0))" ""
    else
        row "panel: install prowlarr again" "❌" "$(($(date +%s) - t0))" "${st}; $(boxlog "$jid2")"
    fi
    t0=$(date +%s)
    out=$(PB restore "$jid" --by "$user" 2>&1)
    sleep 5
    if [[ -f $pcfg/os-check-marker ]] && systemctl is-active -q prowlarr; then
        row "panel: put prowlarr's settings back (and it runs)" "✅" "$(($(date +%s) - t0))" "$out"
    else
        row "panel: put prowlarr's settings back (and it runs)" "❌" "$(($(date +%s) - t0))" "$(echo "$out" | clean); prowlarr $(systemctl is-active prowlarr)"
    fi
else
    row "panel: remove / install / restore" "➖" 0 "prowlarr isn't in this run's apps"
fi
t0=$(date +%s)
if [[ ! -f /install/.jackett.lock ]]; then
    jid=$(PB install jackett --by "$user" 2>&1)
    sleep 4
    PB cancel > /dev/null 2>&1
    st=$(boxjob "$jid")
    dpkg_ok=$(dpkg --audit 2>&1 | head -c 200)
    if [[ $st == cancelled* && -z $dpkg_ok ]]; then
        row "panel: cancel an install (dpkg left consistent)" "✅" "$(($(date +%s) - t0))" "$st"
    else
        row "panel: cancel an install (dpkg left consistent)" "❌" "$(($(date +%s) - t0))" "${st}; dpkg: ${dpkg_ok:-ok}; $(boxlog "$jid")"
    fi
    t0=$(date +%s)
    jid=$(PB install jackett --by "$user" 2>&1)
    st=$(boxjob "$jid")
    sleep 5
    if [[ $st == done* && -f /install/.jackett.lock ]] && systemctl is-active -q "jackett@$user"; then
        row "panel: install jackett after the cancelled one" "✅" "$(($(date +%s) - t0))" ""
    else
        row "panel: install jackett after the cancelled one" "❌" "$(($(date +%s) - t0))" "${st}; jackett@$user $(systemctl is-active "jackett@$user"); $(boxlog "$jid")"
    fi
else
    row "panel: cancel an install" "➖" 0 "jackett already installed"
fi

{
    echo
    echo "Python $(python3 -V 2>&1 | cut -d' ' -f2), nginx $(nginx -v 2>&1 | grep -oE '[0-9.]+$'), PHP $(php -r 'echo PHP_VERSION;' 2> /dev/null || echo none), GCC $(gcc -dumpversion 2> /dev/null || echo none)"
} >> "$out"
exit $failed
