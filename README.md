# netcontrol-plugins

Public plugin packages and one-command online installers for OpenWrt/ImmortalWrt devices running [`netcontrol`](https://github.com/ZqinKing/network_control).

Currently supported target architecture: **`aarch64_cortex-a53`** (e.g. MediaTek MT7981 / MT7986 filogic).

## Available Plugins

### EasyTier (`2.7.0-r1`, `aarch64_cortex-a53`)

Installs `easytier` (`easytier-core` + `easytier-cli` statically linked binaries), `luci-app-easytier`, `luci-i18n-easytier-zh-cn`, and `luci-compat` (skipped automatically if already present).

#### One-line Install (run on device)

```sh
wget -O /tmp/install.sh https://raw.githubusercontent.com/ZqinKing/netcontrol-plugins/main/easytier/install.sh && sh /tmp/install.sh
```

#### Useful Options

```sh
# Preflight check only (no downloads, no changes to the device)
sh /tmp/install.sh --check

# Uninstall packages newly installed by this script (keeps pre-existing luci-compat)
sh /tmp/install.sh --uninstall

# Use a GitHub proxy prefix when direct GitHub access is slow
GH_PROXY=https://ghfast.top sh /tmp/install.sh

# Or point to a self-hosted mirror directory containing the release .ipk files
BASE_URL=https://mirror.example.com/netcontrol-plugins/easytier-v2.7.0-r1 sh /tmp/install.sh
```

#### Device Prerequisites

- Architecture: `aarch64_cortex-a53`
- Pre-installed packages: `kmod-tun` (with `/dev/net/tun` present) and `luci-lua-runtime`
- Free space: `/overlay >= 12 MB`, `/tmp >= 16 MB`
- Standard OpenWrt tools: `opkg`, `sha256sum`, `wget` (or `uclient-fetch`)

#### Notes for `netcontrol` Transparent Bridge Devices

- Installation runs offline against the verified local `.ipk` files (never calls `opkg update`, never uses `--nodeps`).
- Does not touch Dropbear/SSH or restart `uhttpd`/`nginx`; only clears LuCI caches and reloads `rpcd`.
- EasyTier defaults to `enabled='0'`. After installation, configure it via LuCI at `/cgi-bin/luci/admin/vpn/easytier`.
- `netcontrol` maintains its own `bridge netcontrol` and `inet netcontrol_dns` nftables tables, which are unaffected by EasyTier's `fw4` rules.

## Release Verification Helper

```sh
sh tools/release-easytier.sh ~/tmp_easytier
```
