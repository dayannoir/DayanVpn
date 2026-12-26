# DayanVPN on OpenWrt

The Go core can run headlessly on supported OpenWrt routers and provides a SOCKS5/HTTP proxy and web panel. This fork does not publish prebuilt router binaries yet; do not download Arman VPN release binaries and treat them as DayanVPN.

## Requirements

- `x86_64`, `aarch64`, or supported 32-bit ARM router
- Go toolchain compatible with `core/go.mod` and a Linux build environment
- Sufficient router storage for the core and its data

## Build and copy the core

Build the Linux core archives from this source checkout on a Linux build machine:

```bash
./scripts/build-linux-core.sh
```

Choose the archive matching the router architecture from `dist/`, extract the `arman-vpn-core` helper (its filename is retained as an internal compatibility name), and copy it to the router, for example:

```sh
mkdir -p /root/dayanvpn
# Copy the matching locally built core archive to the router, then extract it here.
chmod +x /root/dayanvpn/arman-vpn-core
cd /root/dayanvpn
./arman-vpn-core -setup-server admin
```

The command prints the panel and proxy credentials once. Store them securely. Never expose the panel or proxy ports directly to the public WAN.

## Start at boot

Create `/etc/init.d/dayanvpn` using the router's `procd` service manager and run `/root/dayanvpn/arman-vpn-core -plain` as its command. Enable and start it with:

```sh
chmod +x /etc/init.d/dayanvpn
/etc/init.d/dayanvpn enable
/etc/init.d/dayanvpn start
```

The headless core uses the same Mozilla account and proxy engine as the desktop client. TUN service installation is a separate platform feature; on OpenWrt, use the router's network integration rather than assuming the desktop TUN service is installed.
