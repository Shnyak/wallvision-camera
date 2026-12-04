#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/wallvision-camera.conf"

if [[ "${EUID}" -ne 0 ]]; then
    echo "Run as root: sudo $0" >&2
    exit 1
fi

if [[ ! -r /etc/os-release ]]; then
    echo "Cannot identify operating system." >&2
    exit 1
fi
. /etc/os-release
if [[ "${ID_LIKE:-} ${ID:-}" != *debian* && "${ID:-}" != "raspbian" ]]; then
    echo "This installer currently targets Debian/Raspberry Pi OS." >&2
    exit 1
fi

if [[ -e "$CONFIG_FILE" ]]; then
    echo "Refusing to overwrite $CONFIG_FILE." >&2
    echo "Review it and merge settings manually, then rerun the installer." >&2
    exit 1
fi

# Avoid taking over an already configured camera DHCP/routing setup.
# Detect behavior/configuration, not a particular device hostname or installation name.
if grep -RqsE '^[[:space:]]*dhcp-script[[:space:]]*=' /etc/dnsmasq.d 2>/dev/null ||
   ip rule show 2>/dev/null | grep -F "from ${CAMERA_SUBNET:-192.168.50.0/24}" | grep -F "iif ${CAMERA_IFACE:-eth0}" >/dev/null; then
    echo "An existing custom DHCP hook or camera policy-routing rule was detected." >&2
    echo "This installer will not replace an existing camera-network setup." >&2
    echo "No changes have been made. Review and migrate the current configuration first." >&2
    exit 1
fi

for f in config/wallvision-camera.conf config/dnsmasq.conf \
         scripts/wallvision-camera-firewall scripts/wallvision-camera-nat \
         scripts/wallvision-camera-routing scripts/wallvision-camera-dhcp-event \
         systemd/wallvision-camera-firewall.service \
         systemd/wallvision-camera-nat.service \
         systemd/wallvision-camera-routing.service \
         network/90-wallvision-camera-routing; do
    [[ -f "$ROOT_DIR/$f" ]] || { echo "Missing project file: $f" >&2; exit 1; }
done

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y nftables dnsmasq network-manager iproute2

install -d -m 0755 /etc/wallvision-camera /etc/dnsmasq.d \
    /usr/local/sbin /etc/systemd/system /etc/NetworkManager/dispatcher.d

install -m 0644 "$ROOT_DIR/config/wallvision-camera.conf" "$CONFIG_FILE"
install -m 0644 "$ROOT_DIR/config/dnsmasq.conf" /etc/dnsmasq.d/wallvision-camera.conf
install -m 0755 "$ROOT_DIR/scripts/wallvision-camera-firewall" /usr/local/sbin/wallvision-camera-firewall
install -m 0755 "$ROOT_DIR/scripts/wallvision-camera-nat" /usr/local/sbin/wallvision-camera-nat
install -m 0755 "$ROOT_DIR/scripts/wallvision-camera-routing" /usr/local/sbin/wallvision-camera-routing
install -m 0755 "$ROOT_DIR/scripts/wallvision-camera-dhcp-event" /usr/local/sbin/wallvision-camera-dhcp-event
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-firewall.service" /etc/systemd/system/
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-nat.service" /etc/systemd/system/
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-routing.service" /etc/systemd/system/
install -m 0755 "$ROOT_DIR/network/90-wallvision-camera-routing" /etc/NetworkManager/dispatcher.d/

# Keep forwarding persistent without touching other sysctl settings.
cat > /etc/sysctl.d/90-wallvision-camera.conf <<'SYSCTL'
net.ipv4.ip_forward=1
SYSCTL
sysctl -p /etc/sysctl.d/90-wallvision-camera.conf

# The firewall unit adds only the module-owned table. It never flushes the ruleset.
systemctl daemon-reload
systemctl enable --now wallvision-camera-firewall.service
systemctl enable wallvision-camera-nat.service wallvision-camera-routing.service

# Load the DHCP configuration. This restarts dnsmasq but does not edit its other files.
systemctl enable dnsmasq.service
systemctl restart dnsmasq.service

# Apply routing if the secondary interface is already connected.
systemctl start wallvision-camera-routing.service || true
/usr/local/sbin/wallvision-camera-nat || true

echo
echo "WallVision Camera files installed."
echo "Check: systemctl status wallvision-camera-firewall wallvision-camera-nat wallvision-camera-routing"
echo "The NetworkManager wlan1 profile must use DHCP and ipv4.never-default=yes."
