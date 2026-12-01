#!/bin/bash
# box update: keeps FileBrowser Quantum's setup current, whether or not the panel is installed.
# Never fails box update: problems only warn, and anything changed is put back.

if [[ -f /install/.fbquantum.lock ]]; then
    #shellcheck source=sources/functions/utils
    . /etc/swizzin/sources/functions/utils
    #shellcheck source=sources/functions/fbquantum
    . /etc/swizzin/sources/functions/fbquantum

    fbq_conf="/home/$(_get_master_username 2> /dev/null)/.config/fbquantum/config.yaml"
    # Runs before the nginx update (scripts run in name order). Both branches below check nginx's
    # config after changing it and undo their change if it fails, so don't start on one that already
    # fails: that would only roll back. The next box update tries again.
    if ! nginx -t > /dev/null 2>&1; then
        echo_warn "nginx's config has errors right now, so FileBrowser Quantum's setup wasn't updated (see: nginx -t)"
    elif [[ -f /etc/swizzin/scripts/upgrade/fbquantum.sh && -f $fbq_conf ]] &&
        [[ $(fbquantum_config_version "$fbq_conf") -lt $FBQ_CONFIG_VERSION ]]; then
        # Quantum's own config is older than its nginx config: move both together (with rollback),
        # never the nginx side alone, which would leave Quantum's login unusable.
        echo_progress_start "Updating the FileBrowser Quantum setup"
        bash /etc/swizzin/scripts/upgrade/fbquantum.sh >> "$log" 2>&1 || echo_warn "FileBrowser Quantum setup update failed and was rolled back; see ${log}"
        echo_progress_done
    elif [[ -f /etc/swizzin/scripts/nginx/fbquantum.sh ]]; then
        # keep FileBrowser Quantum's nginx config current (it has its own login page); the copies to
        # go back to live in a private directory made for this run
        prev="$(mktemp -d -t fbquantum-nginx.XXXXXXXX)" || prev=""
        if [[ -n $prev ]]; then
            trap 'rm -rf "$prev"' EXIT
            files=(/etc/nginx/apps/fbquantum.conf /etc/nginx/snippets/fbquantum-proxy.conf)
            saved=()
            for f in "${files[@]}"; do
                [[ -f $f ]] && cp -p "$f" "${prev}/$(basename "$f")" && saved+=("$f")
            done
            if bash /etc/swizzin/scripts/nginx/fbquantum.sh >> "$log" 2>&1 && nginx -t > /dev/null 2>&1; then
                systemctl reload nginx
            else
                # never leave nginx unloadable: put back what was there, take away what wasn't
                for f in "${files[@]}"; do
                    if [[ " ${saved[*]} " == *" ${f} "* ]]; then cp -p "${prev}/$(basename "$f")" "$f"; else rm -f "$f"; fi
                done
                echo_warn "Couldn't refresh FileBrowser Quantum's nginx config; kept the previous one"
            fi
        else
            echo_warn "Couldn't refresh FileBrowser Quantum's nginx config (no temporary directory); kept the previous one"
        fi
    fi
fi
exit 0
