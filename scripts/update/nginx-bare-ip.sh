#!/bin/bash
# With a domain set up, requests to the server's public IP address get no answer; every domain
# and private/LAN address keeps working. Without a domain nothing is blocked.
# See sources/functions/bare_ip. Never fails box update.
if [[ -f /install/.nginx.lock ]]; then
    #shellcheck source=sources/functions/bare_ip
    . /etc/swizzin/sources/functions/bare_ip
    (bare_ip_apply) || echo_warn "Couldn't apply the bare-IP rule; nginx is unchanged"
fi
exit 0
