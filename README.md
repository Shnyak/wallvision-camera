# WallVision Camera

Camera-side network module for the WallVision system on Raspberry Pi OS.

It provides DHCP for a camera on the dedicated Ethernet interface, camera discovery from DHCP leases, selective TCP/UDP DNAT, NAT to a secondary Wi-Fi uplink, and policy routing that leaves the primary system default route unchanged.

## Status
Initial implementation based on a working Raspberry Pi OS 12 (Bookworm), 32-bit armhf deployment on Raspberry Pi 3 Model B+.

The repository contains installer and rollback scripts. Clean-device installation and integration testing are still pending; treat this as an alpha module.

## Network roles

| Role | Default | Purpose |
|---|---|---|
| Primary system uplink | `wlan0` | Main internet route; never selected as camera uplink |
| Camera Wi-Fi uplink | Auto-detected | Secondary Wi-Fi adapter |
| Camera LAN | `eth0` | `192.168.50.1/24` |
| Camera DHCP pool | — | `192.168.50.100–192.168.50.150` |
| Policy routing table | — | `200` |
| Policy rule priority | — | `1000` |

## Wi-Fi adapter selection

By default, `UPLINK_IFACE=""` and the module automatically discovers Wi-Fi devices through NetworkManager. The configured `PRIMARY_UPLINK_IFACE` (default `wlan0`) is always excluded.

- Exactly one secondary Wi-Fi adapter: it is selected.
- No secondary adapter: the installer stops before making changes; runtime detection does not fall back to the primary interface.
- More than one secondary adapter: the module stops and asks for an explicit choice.
- To override detection, set `UPLINK_IFACE="wlanX"` in `/etc/wallvision-camera.conf`. The primary interface is still rejected.

Selection is by Linux network-interface role, not USB port, cable, or adapter model. A different USB Wi-Fi adapter can be used if its driver is supported by the OS. Its interface name may differ.

The module does not configure Wi-Fi credentials or rewrite NetworkManager connection profiles. The selected secondary connection should use DHCP and `ipv4.never-default=yes`.

## Camera port forwarding

The module forwards only explicitly configured ports to the single active camera DHCP lease. The defaults are:

| Protocol | Ports | Typical use |
|---|---|---|
| TCP | 80, 443 | HTTP/HTTPS web interface |
| TCP | 554, 8554 | RTSP control connection |
| TCP | 8000 | Common Hikvision SDK port |
| TCP | 8080, 8443 | Alternative HTTP/HTTPS ports |
| TCP | 8860, 8862 | Existing project camera service ports |
| TCP | 37777 | Common Dahua SDK port |
| UDP | none | Add only when a specific camera requires a known fixed UDP port |

Change `CAMERA_TCP_PORTS` and `CAMERA_UDP_PORTS` in `/etc/wallvision-camera.conf` to match the camera. Both are whitespace-separated port lists; ports must be unique within each protocol and in the range 1–65535. The same port number may be present once in each protocol list.

This is a practical common-port baseline, not a guarantee that every camera will work without configuration. Camera vendors and models can use custom ports.

**RTSP note:** forwarding TCP/554 or TCP/8554 forwards the RTSP control connection only. If the camera negotiates separate dynamic RTP/RTCP UDP media ports, those streams are not automatically forwarded by this list. Use RTSP-over-TCP (interleaved) where supported, or implement a model-specific fixed media-port configuration separately.

**ONVIF discovery note:** UDP/3702 WS-Discovery uses multicast. Adding UDP/3702 to the DNAT list does not relay multicast discovery across interfaces. Discovery across the routed boundary needs a dedicated WS-Discovery relay/proxy or another discovery method.

Do not forward every port or add UDP ports speculatively. Exposing camera administration ports on the secondary Wi-Fi network should be intentional; use a trusted network and restrict access at the firewall/network level where needed.

## Install

```bash
git clone https://github.com/Shnyak/wallvision-camera.git
cd wallvision-camera
sudo ./install.sh
```

The installer saves backups of every managed file before replacing it and records the previous enabled/active states of dnsmasq and nftables. It manages only its dedicated nftables table `wallvision_camera`; it never runs `flush ruleset`, does not edit `/etc/nftables.conf`, and does not modify NetworkManager connection profiles.

If an existing custom camera DHCP hook or camera policy-routing rule is detected, installation stops rather than replacing it.

## Rollback

Run:

```bash
sudo /usr/local/sbin/wallvision-camera-rollback
```

The script asks for confirmation, stops and disables the module's services, removes only the module-owned nftables table and matching policy rule, restores previous copies of managed files (or removes files created by the installer), restores the previous IPv4 forwarding value, and restores the previous enabled/active states of dnsmasq and nftables.

The backup archive is retained under `/var/backups/wallvision-camera-rollback-*`, and the installer can be run again after rollback. Debian packages installed as dependencies are intentionally left installed because other services may use them. NetworkManager Wi-Fi profiles and the primary default route are not changed.

## Configuration and diagnostics

Main configuration: `/etc/wallvision-camera.conf`. DHCP settings: `/etc/dnsmasq.d/wallvision-camera.conf`. Keep interface, subnet, pool, gateway and lease values consistent if changing defaults.

```bash
systemctl status wallvision-camera-firewall wallvision-camera-nat wallvision-camera-routing
journalctl -u wallvision-camera-firewall -u wallvision-camera-nat -u wallvision-camera-routing
nft list table ip wallvision_camera
ip rule show
ip route show table 200
cat /var/lib/misc/dnsmasq.leases
sudo /usr/local/sbin/wallvision-camera-detect-uplink
```

No Docker, Wi-Fi passwords, local SSIDs, device MAC addresses, or device-specific uplink addresses are required.
