#!/bin/sh
# Lets Ghostwire create the VPN without running the whole app as root:
# only the engine gets network-admin rights.
setcap cap_net_admin,cap_net_raw,cap_net_bind_service+ep /usr/bin/ghostwire-core || true
