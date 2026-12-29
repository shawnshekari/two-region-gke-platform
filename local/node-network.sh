#!/bin/sh
# k3d runs this on each node before k3s starts. Together with local/pod-network.conflist it
# sends all traffic between pods through the node's router.
#
# Normally Linux also applies its firewall rules to pods that talk directly over the node's
# internal bridge. That does not work in a rootless container, and without it two things
# break between pods on the same node: service addresses, and network policies.
set -eu
settings=/proc/sys/net/ipv4/conf
# The router answers for every pod address, so that pods send their traffic to it.
echo 1 >"${settings}/default/proxy_arp_pvlan"
# It must not tell pods about the direct path, because that path is closed.
echo 0 >"${settings}/all/send_redirects"
echo 0 >"${settings}/default/send_redirects"
