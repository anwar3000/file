#!/bin/bash
# Fixed IP addresses for the server: cable (ethernet) and Wi-Fi.
#   sudo bash pi-setup/set-ip.sh                      -> cable 192.168.10.251, Wi-Fi 192.168.10.112
#   sudo bash pi-setup/set-ip.sh <cable-ip> <wifi-ip>
#   sudo bash pi-setup/set-ip.sh undo                 -> back to automatic (DHCP)
# The cable is preferred when plugged in; Wi-Fi takes over when it is not.
# Safe: if the network stops working, the old settings come back by themselves after 2 minutes.
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
F=/etc/netplan/90-picloud-static.yaml
if [ "$1" = undo ]; then rm -f "$F"; netplan apply; echo "Back to automatic addresses."; exit 0; fi
ETH_IP="${1:-192.168.10.251}"; WIFI_IP="${2:-192.168.10.112}"
ETH=$(ls /sys/class/net | grep -E '^(en|eth)' | head -1)
WIFI=$(ls /sys/class/net | grep '^wl' | head -1)
GW=$(ip route show default | awk '{print $3; exit}')
[ -n "$GW" ] || { echo "No router found (no network right now?)"; exit 1; }
echo "Router:   $GW"
echo "Cable:    ${ETH:-none}  ->  $ETH_IP"
echo "Wi-Fi:    ${WIFI:-none}  ->  $WIFI_IP"
for ip in $ETH_IP $WIFI_IP; do
  if ! ip -4 addr | grep -q " $ip/" && ping -c 1 -W 1 "$ip" >/dev/null 2>&1; then
    echo "WARNING: $ip is already used by another device on the network."; read -r -p "Continue anyway? [y/N] " a; [ "$a" = y ] || exit 1
  fi
done
read -r -p "Apply these fixed addresses? [y/N] " a; [ "$a" = y ] || exit 0

echo 'network: {config: disabled}' > /etc/cloud/cloud.cfg.d/99-disable-network-config.cfg 2>/dev/null || true
block() { # name ip metric
  cat <<EOF
    $1:
      dhcp4: false
      addresses: [$2/24]
      routes:
        - to: default
          via: $GW
          metric: $3
      nameservers:
        addresses: [$GW, 1.1.1.1, 8.8.8.8]
EOF
}
{
  echo "network:"; echo "  version: 2"
  [ -n "$ETH" ] && { echo "  ethernets:"; block "$ETH" "$ETH_IP" 100; }
  [ -n "$WIFI" ] && { echo "  wifis:"; block "$WIFI" "$WIFI_IP" 600; }   # Wi-Fi name/password stay in the existing file
} > "$F"
chmod 600 "$F"
echo
echo "Applying. If this SSH session freezes, wait 2 minutes: the old settings return by themselves."
echo "Otherwise press ENTER when asked to keep the new settings."
netplan try --timeout 120
echo
ip -4 -br addr | grep -E '^(en|eth|wl)' || true
ping -c 1 -W 3 1.1.1.1 >/dev/null && echo "Internet: OK" || echo "Internet: NOT reachable"
systemctl is-active --quiet cloudflared && echo "Tunnel: OK" || true
echo "In the app set the Home address to: http://$ETH_IP:4046"
