#!/usr/bin/env bash
# box remove fbquantum — removes the app, its settings, its socket group and its nginx config. Your files
# are not touched.

#shellcheck source=sources/functions/utils
. /etc/swizzin/sources/functions/utils
#shellcheck source=sources/functions/fbquantum
. /etc/swizzin/sources/functions/fbquantum

username="$(cut -d: -f1 < /root/.master.info)"

systemctl disable -q --now fbquantum.service 2> /dev/null
rm -f /etc/systemd/system/fbquantum.service
systemctl daemon-reload
rm -rf /opt/fbquantum "/home/${username}/.config/fbquantum"
reload=false
if [[ -f /etc/nginx/apps/fbquantum.conf ]]; then
    rm -f /etc/nginx/apps/fbquantum.conf /etc/nginx/snippets/fbquantum-proxy.conf
    reload=true
fi
# the socket's group (and with it nginx's membership); the reload drops it from nginx's workers
if getent group "$FBQ_SOCK_GROUP" > /dev/null; then
    groupdel "$FBQ_SOCK_GROUP"
    reload=true
fi
[[ $reload == true ]] && systemctl reload nginx
rm -f /install/.fbquantum.lock
