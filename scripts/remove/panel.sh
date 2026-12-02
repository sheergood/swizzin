#!/bin/bash
#shellcheck source=sources/functions/panel
. /etc/swizzin/sources/functions/panel

systemctl disable --now -q panel
rm -rf /srv/panel > /dev/null 2>&1
rm -rf /opt/swizzin
rm -rf /opt/.venv/swizzin
if [ -z "$(ls -A /opt/.venv)" ]; then
    rm -rf /opt/.venv
fi
rm -f /etc/nginx/apps/panel.conf
rm -f /etc/sudoers.d/panel
# what the panel's root helpers leave behind; fail2ban settings made in the panel
# (/etc/fail2ban/jail.d/zz-swizzin-panel.local, swizzin_ignoreip in swizzin-web.local) stay in force
rm -f /var/lib/swizzin/apt-upgrade.json /var/lib/swizzin/apt-upgrade.log
rm /etc/cron.d/set_interface > /dev/null 2>&1
panel_smart_remove
panel_f2b_remove
panel_disk_remove
panel_sensors_remove
panel_host_remove
panel_updates_remove
panel_metrics_remove
panel_box_remove
panel_f2b_web_remove
rm /install/.panel.lock
