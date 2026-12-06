#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="/etc/wallvision-camera.conf"
STATE_DIR="/var/lib/wallvision-camera"
BACKUP_DIR="$STATE_DIR/backup"
MANIFEST="$STATE_DIR/managed-files.list"
STATE="$STATE_DIR/install-state"

[[ "$EUID" -eq 0 ]] || { echo "Run as root: sudo $0" >&2; exit 1; }
[[ -r /etc/os-release ]] || { echo "Cannot identify operating system." >&2; exit 1; }
. /etc/os-release
if [[ "${ID_LIKE:-} ${ID:-}" != *debian* && "${ID:-}" != "raspbian" ]]; then
    echo "This installer currently targets Debian/Raspberry Pi OS." >&2
    exit 1
fi
[[ ! -e "$CONFIG_FILE" ]] || { echo "Refusing to overwrite $CONFIG_FILE."; exit 1; }
[[ ! -e "$STATE_DIR" ]] || { echo "Installation state already exists at $STATE_DIR; use rollback or inspect it first."; exit 1; }

# Do not take over an existing custom camera DHCP hook or policy rule.
if grep -RqsE '^[[:space:]]*dhcp-script[[:space:]]*=' /etc/dnsmasq.d 2>/dev/null ||
   ip rule show 2>/dev/null | grep -F "from 192.168.50.0/24" | grep -F "iif eth0" >/dev/null; then
    echo "An existing custom DHCP hook or camera policy-routing rule was detected." >&2
    echo "No changes have been made. Review and migrate the current setup first." >&2
    exit 1
fi

REQUIRED_FILES=(
    config/wallvision-camera.conf config/dnsmasq.conf
    scripts/wallvision-camera-firewall scripts/wallvision-camera-nat
    scripts/wallvision-camera-routing scripts/wallvision-camera-dhcp-event
    scripts/wallvision-camera-detect-uplink scripts/wallvision-camera-rollback
    systemd/wallvision-camera-firewall.service
    systemd/wallvision-camera-nat.service
    systemd/wallvision-camera-routing.service
    network/90-wallvision-camera-routing
)
for f in "${REQUIRED_FILES[@]}"; do
    [[ -f "$ROOT_DIR/$f" ]] || { echo "Missing project file: $f" >&2; exit 1; }
done

. "$ROOT_DIR/config/wallvision-camera.conf"

# This table is exclusively owned by the module. Never flush or replace a
# pre-existing table that may belong to another firewall component.
if command -v nft >/dev/null 2>&1 && nft list table "$NFT_FAMILY" "$NFT_TABLE" >/dev/null 2>&1; then
    echo "nftables table $NFT_FAMILY $NFT_TABLE already exists; refusing to take ownership." >&2
    echo "No changes have been made. Inspect the existing table before installation." >&2
    exit 1
fi

# The module owns its routing table and priority. Refuse to share either with
# pre-existing rules/routes, so rollback cannot disturb another service.
if ip route show table "$ROUTING_TABLE" 2>/dev/null | grep -q .; then
    echo "Routing table $ROUTING_TABLE is already in use; no changes have been made." >&2
    exit 1
fi
if ip rule show 2>/dev/null | awk -F: -v p="$ROUTING_PRIORITY" '$1 + 0 == p {found=1} END {exit !found}'; then
    echo "Policy-rule priority $ROUTING_PRIORITY is already in use; no changes have been made." >&2
    exit 1
fi

# Resolve and validate the role before making any system changes. A disconnected
# adapter is acceptable as long as NetworkManager enumerates it as Wi-Fi.
if [[ -n "$UPLINK_IFACE" ]]; then
    [[ "$UPLINK_IFACE" != "$PRIMARY_UPLINK_IFACE" ]] || {
        echo "UPLINK_IFACE cannot equal PRIMARY_UPLINK_IFACE." >&2; exit 1;
    }
    SELECTED_UPLINK_IFACE="$UPLINK_IFACE"
    [[ "$(nmcli -g GENERAL.TYPE device show "$SELECTED_UPLINK_IFACE" 2>/dev/null || true)" == "wifi" ]] || {
        echo "Configured UPLINK_IFACE '$SELECTED_UPLINK_IFACE' is not a NetworkManager Wi-Fi device." >&2; exit 1;
    }
else
    mapfile -t WIFI_CANDIDATES < <(
        nmcli -t -f DEVICE,TYPE device 2>/dev/null |
        awk -F: -v primary="$PRIMARY_UPLINK_IFACE" '$2 == "wifi" && $1 != primary {print $1}' |
        sort -u
    )
    if (( ${#WIFI_CANDIDATES[@]} != 1 )); then
        echo "Expected exactly one secondary Wi-Fi adapter (excluding '$PRIMARY_UPLINK_IFACE'); found ${#WIFI_CANDIDATES[@]}." >&2
        echo "No changes have been made. Connect one adapter or set UPLINK_IFACE explicitly." >&2
        exit 1
    fi
    SELECTED_UPLINK_IFACE="${WIFI_CANDIDATES[0]}"
fi

install -d -m 0700 "$BACKUP_DIR"
: > "$MANIFEST"
MANAGED_PATHS=(
    /etc/wallvision-camera.conf
    /etc/dnsmasq.d/wallvision-camera.conf
    /usr/local/sbin/wallvision-camera-firewall
    /usr/local/sbin/wallvision-camera-nat
    /usr/local/sbin/wallvision-camera-routing
    /usr/local/sbin/wallvision-camera-dhcp-event
    /usr/local/sbin/wallvision-camera-detect-uplink
    /usr/local/sbin/wallvision-camera-rollback
    /etc/systemd/system/wallvision-camera-firewall.service
    /etc/systemd/system/wallvision-camera-nat.service
    /etc/systemd/system/wallvision-camera-routing.service
    /etc/NetworkManager/dispatcher.d/90-wallvision-camera-routing
    /etc/sysctl.d/90-wallvision-camera.conf
)
for path in "${MANAGED_PATHS[@]}"; do
    printf '%s\n' "$path" >> "$MANIFEST"
    if [[ -e "$path" || -L "$path" ]]; then
        install -d "$BACKUP_DIR$(dirname "$path")"
        cp -a "$path" "$BACKUP_DIR$path"
    fi
done

is_enabled() { systemctl is-enabled "$1" >/dev/null 2>&1 && echo yes || echo no; }
is_active() { systemctl is-active "$1" >/dev/null 2>&1 && echo yes || echo no; }
cat > "$STATE" <<STATE_EOF
NFT_FAMILY='$NFT_FAMILY'
NFT_TABLE='$NFT_TABLE'
ROUTING_PRIORITY='$ROUTING_PRIORITY'
ROUTING_TABLE='$ROUTING_TABLE'
CAMERA_IFACE='$CAMERA_IFACE'
CAMERA_SUBNET='$CAMERA_SUBNET'
SELECTED_UPLINK_IFACE='$SELECTED_UPLINK_IFACE'
IP_FORWARD_BEFORE='$(sysctl -n net.ipv4.ip_forward)'
DNSMASQ_ENABLED='$(is_enabled dnsmasq.service)'
DNSMASQ_ACTIVE='$(is_active dnsmasq.service)'
NFTABLES_ENABLED='$(is_enabled nftables.service)'
NFTABLES_ACTIVE='$(is_active nftables.service)'
WV_FIREWALL_ENABLED='$(is_enabled wallvision-camera-firewall.service)'
WV_FIREWALL_ACTIVE='$(is_active wallvision-camera-firewall.service)'
WV_NAT_ENABLED='$(is_enabled wallvision-camera-nat.service)'
WV_NAT_ACTIVE='$(is_active wallvision-camera-nat.service)'
WV_ROUTING_ENABLED='$(is_enabled wallvision-camera-routing.service)'
WV_ROUTING_ACTIVE='$(is_active wallvision-camera-routing.service)'
STATE_EOF
chmod 0600 "$STATE"

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y nftables dnsmasq network-manager iproute2

# Recheck after installing the nftables tooling, still before writing module
# configuration or enabling services.
if nft list table "$NFT_FAMILY" "$NFT_TABLE" >/dev/null 2>&1; then
    echo "nftables table $NFT_FAMILY $NFT_TABLE appeared during dependency installation." >&2
    echo "Stop here and inspect it; rollback the saved installer state if needed." >&2
    exit 1
fi

install -d -m 0755 /etc/dnsmasq.d /usr/local/sbin /etc/systemd/system /etc/NetworkManager/dispatcher.d
install -m 0644 "$ROOT_DIR/config/wallvision-camera.conf" "$CONFIG_FILE"
install -m 0644 "$ROOT_DIR/config/dnsmasq.conf" /etc/dnsmasq.d/wallvision-camera.conf
for script in wallvision-camera-firewall wallvision-camera-nat wallvision-camera-routing wallvision-camera-dhcp-event wallvision-camera-detect-uplink wallvision-camera-rollback; do
    install -m 0755 "$ROOT_DIR/scripts/$script" "/usr/local/sbin/$script"
done
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-firewall.service" /etc/systemd/system/
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-nat.service" /etc/systemd/system/
install -m 0644 "$ROOT_DIR/systemd/wallvision-camera-routing.service" /etc/systemd/system/
install -m 0755 "$ROOT_DIR/network/90-wallvision-camera-routing" /etc/NetworkManager/dispatcher.d/

cat > /etc/sysctl.d/90-wallvision-camera.conf <<'SYSCTL'
net.ipv4.ip_forward=1
SYSCTL
sysctl -p /etc/sysctl.d/90-wallvision-camera.conf

systemctl daemon-reload
systemctl enable --now wallvision-camera-firewall.service
systemctl enable wallvision-camera-nat.service wallvision-camera-routing.service
systemctl enable dnsmasq.service
systemctl restart dnsmasq.service
systemctl start wallvision-camera-routing.service || true
/usr/local/sbin/wallvision-camera-nat || true

echo
echo "WallVision Camera installed."
echo "Selected camera uplink: $(/usr/local/sbin/wallvision-camera-detect-uplink)"
echo "Rollback: sudo /usr/local/sbin/wallvision-camera-rollback"
echo "The rollback restores previous files and service states; installed Debian packages are kept."
