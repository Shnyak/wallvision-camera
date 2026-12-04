# WallVision Camera

Camera-side network module for the WallVision system on Raspberry Pi OS.

It provides:
- DHCP for a camera connected to the dedicated Ethernet interface;
- dynamic camera discovery from active DHCP leases (no hard-coded camera MAC/IP);
- selective DNAT for configured camera service ports;
- NAT masquerading from the camera LAN to a secondary Wi-Fi uplink;
- policy routing that keeps the primary system default route unchanged;
- NetworkManager dispatcher integration for DHCP changes and link state.

## Status

Initial implementation based on a working Raspberry Pi OS 12 (Bookworm), 32-bit armhf deployment on Raspberry Pi 3 Model B+.

The repository contains the installer and service files. It has **not yet been installed or integration-tested on a clean device**. Treat this first revision as an initial/alpha module, not a signed release.

## Network model

| Role | Default interface | Default configuration |
|---|---|---|
| Primary system uplink | `wlan0` | Managed separately; remains the main default route |
| Camera-side Wi-Fi uplink | `wlan1` | DHCP via NetworkManager; must have `ipv4.never-default=yes` |
| Camera LAN | `eth0` | `192.168.50.1/24` |
| Camera DHCP pool | — | `192.168.50.100–192.168.50.150` |
| Policy routing table | — | `200` |
| Policy rule priority | — | `1000` |

Defaults are documented in `config/wallvision-camera.conf` and `config/dnsmasq.conf`. If you change the camera interface, gateway, DHCP range, or lease duration, update both the module config and the matching values in `/etc/dnsmasq.d/wallvision-camera.conf`.

The module does not configure Wi-Fi credentials and does not rewrite NetworkManager connection profiles. Configure the secondary Wi-Fi connection yourself and bind it to the intended interface.

## Install

On a supported Raspberry Pi OS system:

```bash
git clone https://github.com/Shnyak/wallvision-camera.git
cd wallvision-camera
sudo ./install.sh
```

The installer installs the required Debian packages, writes module-owned configuration and service files, enables IPv4 forwarding, and enables the module services.

**Important:** review the target device's existing firewall and dnsmasq configuration before installation. The module uses a dedicated nftables table named `wallvision_camera` and does not issue `flush ruleset`. It does not modify `/etc/nftables.conf` or existing NetworkManager profiles. The installer refuses to overwrite an existing `/etc/wallvision-camera.conf`.

If an existing camera-network setup is already present, the installer stops rather than replacing DHCP hooks or policy-routing rules. Review the existing configuration and migrate it deliberately before installation.

## Configuration

The primary settings are in `/etc/wallvision-camera.conf`:

- `CAMERA_IFACE`
- `UPLINK_IFACE`
- `CAMERA_SUBNET`
- `CAMERA_DHCP_RANGE_START`, `CAMERA_DHCP_RANGE_END`
- `CAMERA_GATEWAY`
- `ROUTING_TABLE`, `ROUTING_PRIORITY`
- `CAMERA_PORTS` (space-separated TCP ports)

DHCP server settings are in `/etc/dnsmasq.d/wallvision-camera.conf`. Keep its interface, subnet, pool, gateway and lease duration consistent with the module config.

## Services and diagnostics

```bash
systemctl status wallvision-camera-firewall wallvision-camera-nat wallvision-camera-routing
journalctl -u wallvision-camera-firewall -u wallvision-camera-nat -u wallvision-camera-routing
nft list table ip wallvision_camera
ip rule show
ip route show table 200
cat /var/lib/misc/dnsmasq.leases
```

The firewall service initializes the module-owned table at boot. If the system-wide nftables service is manually restarted later, restart `wallvision-camera-firewall.service` as well so its table is recreated.

## Safety and scope

- No Docker build or runtime is required.
- No Wi-Fi passwords, local SSIDs, device MAC addresses, or device-specific uplink addresses belong in this repository.
- The module manages only its own nftables table.
- The module does not change the primary default route.
- The initial installer does not remove or replace pre-existing camera-network services or configuration.
