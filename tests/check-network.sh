#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

scripts=(
  install.sh
  network/90-wallvision-camera-routing
  scripts/wallvision-camera-detect-uplink
  scripts/wallvision-camera-dhcp-event
  scripts/wallvision-camera-firewall
  scripts/wallvision-camera-nat
  scripts/wallvision-camera-rollback
  scripts/wallvision-camera-routing
)

for script in "${scripts[@]}"; do
  bash -n "$script"
  printf 'syntax OK: %s\n' "$script"
done

grep -Fq 'nft -c -f "$NFT_TMP"' scripts/wallvision-camera-firewall
grep -Fq 'nft -f "$NFT_TMP"' scripts/wallvision-camera-firewall
grep -Fq 'already exists; refusing to take ownership' install.sh
grep -Fq 'CAMERA_DHCP_LEASE="7d"' config/wallvision-camera.conf
grep -Fq 'PRIMARY_UPLINK_IFACE="wlan0"' config/wallvision-camera.conf
printf 'static network safety checks OK\n'
