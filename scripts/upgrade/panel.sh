#!/bin/bash
# Temporary upgrade script for the panel until panel becomes more self-sufficient

if [[ -f /install/.panel.lock ]]; then
    #shellcheck source=sources/functions/panel
    . /etc/swizzin/sources/functions/panel
    if ! dpkg -s acl > /dev/null 2>&1; then
        echo_progress_start "Modifying ACLs for swizzin group to prevent panel issues"
        apt_install acl
        setfacl -m g:swizzin:rx /home/*
        echo_progress_done
    fi
    PANEL_PREV=${PANEL_PREV:-$(panel_git rev-parse HEAD 2> /dev/null)}
    # A panel commit that didn't start last time was rolled back: don't take the panel down for it again
    # on every box update. A newer commit is tried as usual.
    panel_skip=no
    if [[ -s $PANEL_FAILED ]]; then
        panel_git fetch -q >> "${log}" 2>&1
        panel_failed=$(head -n1 "$PANEL_FAILED")
        if [[ $(panel_git rev-parse -q --verify '@{u}' 2> /dev/null) == "$panel_failed" ]]; then
            echo_warn "Panel ${panel_failed:0:7} didn't start last time and was rolled back; staying on the current panel until a newer one is out (to try it again: rm ${PANEL_FAILED} && box update)"
            panel_skip=yes
        fi
    fi
    if [[ $panel_skip == no ]]; then
        echo_progress_start "Downloading latest panel commits"
        panel_git pull >> ${log} 2>&1 || { PANELRESET=1; }
        if [[ $PANELRESET == 1 ]]; then
            echo_warn "Working around unclean git repo"
            panel_git fetch origin "$PANEL_BRANCH" >> ${log} 2>&1
            cp -a /opt/swizzin/core/custom /opt/swizzin/core/custom.tmp
            panel_git reset --hard "origin/$PANEL_BRANCH" >> ${log} 2>&1
            mv /opt/swizzin/core/custom.tmp/* /opt/swizzin/core/custom/ >> ${log} 2>&1
            rm -rf /opt/swizzin/core/custom.tmp
        fi
        echo_progress_done "Commits pulled"
        echo_progress_start "Checking pip for new panel dependencies"
        # the exact packages the running panel uses, so a rollback can put them back too
        panel_pip_frozen=$(panel_pip_snapshot)
        if ! /opt/.venv/swizzin/bin/python /opt/swizzin/tests/test_requirements.py >> ${log} 2>&1; then
            /opt/.venv/swizzin/bin/pip install --upgrade pip wheel >> ${log} 2>&1
            /opt/.venv/swizzin/bin/pip install -r /opt/swizzin/requirements.txt >> ${log} 2>&1
            chown -R swizzin: /opt/.venv/swizzin
        fi
        echo_progress_done "Depends up-to-date"
        echo_progress_start "Restarting Panel"
        panel_restart_or_rollback "$PANEL_PREV" "$panel_pip_frozen"
        rm -f "$panel_pip_frozen"
    fi
    # tighten sudo to the checked wrapper as soon as the panel code supports it
    (panel_sudoers) || echo_warn "Couldn't update the panel's sudo rules; kept the current ones"
    echo_progress_done "Done!"
fi
