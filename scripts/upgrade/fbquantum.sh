#!/usr/bin/env bash
# box upgrade fbquantum — newest stable FileBrowser Quantum, rolled back automatically if it fails to start.
# Also moves older installs to the current setup (config version in config.yaml): private unix socket
# that only nginx can open, own login page like the original File Browser, and no way for it to log you
# out of the dashboard. box update runs this too when the setup is older (scripts/update/fbquantum.sh).

#shellcheck source=sources/functions/utils
. /etc/swizzin/sources/functions/utils
#shellcheck source=sources/functions/fbquantum
. /etc/swizzin/sources/functions/fbquantum

if [[ ! -f /install/.fbquantum.lock ]]; then
    echo_error "FileBrowser Quantum does not appear to be installed!"
    exit 1
fi

username="$(_get_master_username)"
confdir="/home/${username}/.config/fbquantum"
config="${confdir}/config.yaml"
db="${confdir}/fbquantum.db"
unit="/etc/systemd/system/fbquantum.service"
ngxconf="/etc/nginx/apps/fbquantum.conf"
ngxsnippet="/etc/nginx/snippets/fbquantum-proxy.conf"
current="$(fbquantum_installed_version)"

cfgver="$(fbquantum_config_version "$config")"
migrate=false
[[ $cfgver -lt $FBQ_CONFIG_VERSION ]] && migrate=true

read -r latest _ <<< "$(fbquantum_latest_stable)"
if [[ -z $latest ]]; then
    if [[ $migrate == false ]]; then
        echo_warn "Couldn't check for a newer FileBrowser Quantum; nothing was changed (${current:-unknown} stays)"
        exit 0
    fi
    echo_info "Couldn't check for a newer FileBrowser Quantum; updating the setup and keeping ${current:-the installed version}"
elif [[ $latest == "$current" && $migrate == false ]]; then
    echo_success "FileBrowser Quantum is already up to date (${current})"
    exit 0
fi

# Copies to roll back to go in a private directory made for this run (root only, removed on exit), so
# nothing another user put in /tmp, and nothing left over from an earlier run, can be restored.
backup="$(mktemp -d -t fbquantum-upgrade.XXXXXXXX)" || { echo_error "Couldn't make a directory for the rollback copies; nothing was changed"; exit 1; }
trap 'rm -rf "$backup"' EXIT

fetched=false
if [[ -n $latest && $latest != "$current" ]]; then
    echo_progress_start "Upgrading FileBrowser Quantum ${current:-?} -> ${latest}"
    tag="$(fbquantum_fetch)" || exit 1    # nothing changed yet; the old version keeps running
    fetched=true
    echo_progress_done "Downloaded ${tag}"
fi

# The database is only copied while Quantum is stopped, together with its -wal/-shm files (recent
# changes live in the -wal until Quantum folds them into the main file).
systemctl stop fbquantum
saved=()
for f in "$db" "${db}-wal" "${db}-shm" "$config" "$unit" "$ngxconf" "$ngxsnippet"; do
    [[ -f $f ]] || continue
    if ! cp -p "$f" "${backup}/$(basename "$f")"; then
        echo_error "Couldn't copy ${f} for the rollback; nothing was changed"
        [[ $fetched == true && -f ${FBQ_BIN}.bak ]] && mv -f "${FBQ_BIN}.bak" "$FBQ_BIN"
        systemctl start fbquantum
        exit 1
    fi
    saved+=("$f")
done
rm -f "${db}.pre-upgrade" "${config}.pre-upgrade"    # rollback copies of earlier versions of this script

was_saved() {
    local s
    for s in "${saved[@]}"; do [[ $s == "$1" ]] && return 0; done
    return 1
}

if [[ $migrate == true ]]; then
    echo_progress_start "Updating the FileBrowser Quantum setup"
    if [[ $cfgver -lt 4 ]]; then
        # Accounts from earlier setups (single sign-on, Nov 27 2026) can't sign in with a password, so
        # Quantum starts with a fresh database. Your files are untouched; the old one is kept next to it.
        for f in "$db" "${db}-wal" "${db}-shm"; do [[ -f $f ]] && mv -f "$f" "${f/fbquantum.db/fbquantum.db.before-v4}"; done
    fi
    fbquantum_socket_group >> "$log" 2>&1 || echo_warn "Couldn't set up the ${FBQ_SOCK_GROUP} group for FileBrowser Quantum's socket"
    fbquantum_write_config "$username" "$confdir"
    if [[ $cfgver -lt 4 ]] && ! fbquantum_set_account "$username" "$confdir" "$(_get_user_password "$username")" >> "$log" 2>&1; then
        echo_warn "Could not create the FileBrowser Quantum account"
    fi
    fbquantum_write_unit "$username" "$confdir"
    bash /etc/swizzin/scripts/nginx/fbquantum.sh
    echo_progress_done
fi

systemctl start fbquantum
if fbquantum_healthy && nginx -t > /dev/null 2>&1; then
    systemctl reload nginx    # also gives nginx's workers a new socket group
    rm -f "${FBQ_BIN}.bak"
    echo_success "FileBrowser Quantum is ready ($(fbquantum_installed_version))"
else
    echo_warn "The new setup did not start; restoring the previous one"
    systemctl stop fbquantum
    [[ $fetched == true && -f ${FBQ_BIN}.bak ]] && mv -f "${FBQ_BIN}.bak" "$FBQ_BIN"
    if [[ $migrate == true && $cfgver -lt 4 ]]; then
        for f in "${db}.before-v4" "${db}.before-v4-wal" "${db}.before-v4-shm"; do [[ -f $f ]] && mv -f "$f" "${f/fbquantum.db.before-v4/fbquantum.db}"; done
    fi
    # the database exactly as it was: a -wal/-shm the new version left behind must not be replayed
    # onto the old file
    for f in "$db" "${db}-wal" "${db}-shm"; do
        if was_saved "$f"; then cp -p "${backup}/$(basename "$f")" "$f"; else rm -f "$f"; fi
    done
    for f in "$config" "$unit" "$ngxconf" "$ngxsnippet"; do
        was_saved "$f" && cp -p "${backup}/$(basename "$f")" "$f"
    done
    systemctl daemon-reload
    systemctl start fbquantum
    nginx -t > /dev/null 2>&1 && systemctl reload nginx
    echo_error "Upgrade failed and was rolled back; see: journalctl -u fbquantum"
    exit 1
fi
