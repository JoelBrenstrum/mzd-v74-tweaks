# CMU software versions

Which programs and libraries the CMU has, and how each version is known. All values are from firmware
74.00.324; another firmware can differ.

## Known

Read on a vehicle on 2026-12-24 with [sysinfo.sh](tools/sysinfo.md), except where noted.

| Software | Version | Notes |
| --- | --- | --- |
| Kernel | 3.0.35, ARMv7 with NEON | no `/proc/config.gz` |
| BusyBox | 1.19.2 | [CMU BusyBox](CMU-BusyBox.md) |
| OpenSSL | 1.0.1u | TLS 1.1 and 1.2, SNI, AES-GCM, SHA-256 |
| curl | 7.23.1 | no SSL: `http` and `ftp`, not `https` |
| OpenSSH | 5.9p1 | client and server |
| Lua | 5.1.5 | modules: LuaSocket 2.0.2, LuaPOSIX 5.1.19, cjson 2.1.0; no `ssl`, no `lsqlite3` |
| SQLite | 3.7.5 | |
| Zip, UnZip | 3.0, 6.00 | |
| D-Bus | 1.6.4 | |
| syslog-ng | 3.3.5 | |
| GStreamer | 0.10.35 | |
| ALSA `aplay` | 1.0.24.2 | |
| Opera | 12.10 | text inside `/jci/opera/opera` |
| wpa_supplicant, hostapd | 2.6 | |
| iw | 0.9.21 | no `iwconfig` |
| iproute2 | ss120105 | |
| iptables | 1.4.12.2 | |
| pppd | 2.4.5 | |
| udev | 168 | |
| strace | 4.6 | |
| e2fsprogs | 1.42.6 | |
| i2c-tools, mtd-utils | 3.0.3, 1.5.0 | |

Not installed: `gdbserver`, `dnsmasq`, `dhcpcd`, `weston`, `Xorg`, `python`, `perl`.

## Limits for compiled shims

| Library | Newest symbol version |
| --- | --- |
| glibc 2.11.1 | `GLIBC_2.11` |
| libstdc++ 6.0.14 | `GLIBCXX_3.4.14`, `CXXABI_1.3.4` |

Mazda's own programs were built with GCC 4.5.2 (compiler notes inside `/jci` programs).

Other libraries: zlib 1.2.5, libxml2 2.8.0, GLib 2.22, libpng 1.2.44, libjpeg 8, libusb 1.0, Wayland client,
EGL and GLES 2. Missing: GnuTLS, bzip2, lzma.

## Storage

| Location | Type | Free in this reading |
| --- | --- | --- |
| `/` | `relfs`, read-only | 118 MiB |
| `/tmp` | `tmpfs`, 93 MiB | 89 MiB |
| `/data_persist` | not a separate mount | 527 MiB |
| USB stick | `vfat`, read-write, no `noexec` | |

## GitHub over Wi-Fi

Read on the same vehicle over `wlan0`, from Scripts Runner with the installer open:

| Host | TLS | Cipher | Answer |
| --- | --- | --- | --- |
| `github.com` | 1.2 | ECDHE-ECDSA-AES128-GCM-SHA256 | 200 |
| `release-assets.githubusercontent.com` | 1.2 | ECDHE-RSA-AES128-GCM-SHA256 | 404, expected for `/` |

OpenSSL reports `unable to get local issuer certificate`: it does not trust the certificate, so a download needs
its own check, such as a signature. No file has been downloaded this way in a vehicle yet.

## Recording them

1. Copy `development/tools/sysinfo.sh` to `scripts/` on the USB stick.
2. Join Wi-Fi in the car.
3. In the installer open **Tools -> Scripts Runner**, choose `sysinfo.sh`, set **Timeout** to `5 minutes` and select **Run**.
4. Open `sysinfo/versions.md` on the stick, read it, and move its values into the table above.

The other files in `sysinfo/` hold vehicle data and must not be published. See [sysinfo.sh](tools/sysinfo.md).
