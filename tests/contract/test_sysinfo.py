"""System information collector: the shareable versions.md of development/tools/sysinfo.sh, with fake CMU programs."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "development/tools/sysinfo.sh"
MAC = "12:34:56:78:9a:bc"

FAKES = {
    "openssl": """
case "$1" in
    version) echo 'OpenSSL 1.0.1c 10 May 2012' ;;
    s_client)
        [ "$2" != -help ] || { echo 'unknown option -help'; echo ' -tls1_2 - just use TLSv1.2'; echo ' -servername host'; exit 1; }
        echo "$3" >> "$FAKE_LOG"
        cat >/dev/null
        printf 'SSL-Session:\\n    Protocol  : TLSv1.2\\n    Cipher    : ECDHE-RSA-AES128-GCM-SHA256\\nHTTP/1.1 200 OK\\r\\nServer: x\\n' ;;
    ciphers) echo 'ECDHE-RSA-AES128-GCM-SHA256:AES128-GCM-SHA256:AES128-SHA' ;;
    dgst) cat >/dev/null ;;
esac""",
    "curl": "printf 'curl 7.21 (arm) | libcurl\\nProtocols: file ftp http\\nFeatures: IPv6 Largefile\\n'",
    "zip": "printf 'Copyright (c) 1990-2008 Info-ZIP\\nThis is Zip 3.0 (July 5th 2008), by Info-ZIP.\\n'",
    "strace": "exit 3",
    "iw": f"echo 'iw version 3.1 {MAC}'",
    "bluetoothd": "echo started >> \"$FAKE_LOG\"",
    "lua": """
case "$1$2" in
    -v) echo 'Lua 5.1.4  Copyright (C) 1994-2008 Lua.org, PUC-Rio' >&2 ;;
    *"'socket'"*) echo 'LuaSocket 2.0.2' ;;
    *) echo 'not installed' ;;
esac""",
    "route": "printf '%b' \"$FAKE_ROUTES\"",
    "ip": "[ \"$1\" != route ] || printf '%b' \"$FAKE_POLICY_ROUTES\"",
    "ifconfig": """
printf 'lo        Link encap:Local Loopback\\n          inet addr:127.0.0.1  Mask:255.0.0.0\\n'
printf 'wlan0     Link encap:Ethernet\\n          inet addr:192.168.7.9  Mask:255.255.255.0\\n'""",
    "dmesg": "echo boot",
}


def cells(text):
    rows = {}
    for line in text.splitlines():
        if line.startswith("| "):
            parts = line.strip("| ").split(" | ")
            assert len(parts) == 2, line
            rows[parts[0].strip("`")] = parts[1]
    return rows


def run(base, routes, extra=()):
    usb, fake_bin, libs = base / "usb", base / "bin", base / "lib"
    for folder in (usb, fake_bin, libs):
        folder.mkdir()
    for name, body in FAKES.items():
        tool = fake_bin / name
        tool.write_text("#!/bin/sh\n" + body + "\n", encoding="utf-8")
        tool.chmod(0o755)
    if not shutil.which("strings"):
        (fake_bin / "strings").write_text("#!/bin/sh\ntr -c '[:print:]' '\\n' < \"$1\"\n", encoding="utf-8")
        (fake_bin / "strings").chmod(0o755)
    (fake_bin / "sqlite3").symlink_to("busybox")
    (fake_bin / "busybox").write_text("#!/bin/sh\necho 'BusyBox v1.19.2 (fake) multi-call binary.'\n", encoding="utf-8")
    (fake_bin / "busybox").chmod(0o755)
    (libs / "libcrypto.so.1.0.0").write_bytes(b"\0Big Number part of OpenSSL 1.0.1u  22 Sep 2016\0")
    (libs / "libstdc++.so.6.0.14").write_bytes(b"\0".join([b"", b"GLIBCXX_3.4.9", b"GLIBCXX_3.4.14", b"GLIBCXX_3.4", b"GLIBCXX_FORCE_NEW", b""]))
    (libs / "libstdc++.so.6.0.14-gdb.py").write_text("", encoding="utf-8")
    (libs / "libstdc++.so.6").symlink_to("libstdc++.so.6.0.14")
    opera = base / "opera"
    opera.write_bytes(b"\0Mozilla/4.0 (Windows 98; US) Opera 12.10 [en]\0")
    mounts = base / "mounts"
    mounts.write_text(f"/dev/sdb1 {usb} vfat rw,noexec 0 0\n", encoding="utf-8")
    log = base / "log"
    log.write_text("", encoding="utf-8")
    env = dict(os.environ, PATH=f"{fake_bin}:{os.environ['PATH']}", USB_MOUNT=str(usb), PROC_MOUNTS=str(mounts),
               LIB_DIRS=str(libs), BIN_DIRS=str(fake_bin), OPERA_BIN=str(opera), FAKE_LOG=str(log), FAKE_ROUTES=routes,
               FAKE_POLICY_ROUTES="")
    env.update(extra)
    result = subprocess.run(["/bin/sh", str(SCRIPT)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            universal_newlines=True, timeout=120)
    assert result.returncode == 0, result.stdout
    assert result.stdout.strip().endswith(f"Saved to {usb}/sysinfo"), result.stdout
    return (usb / "sysinfo/versions.md").read_text(encoding="utf-8"), log.read_text(encoding="utf-8")


def with_base(check):
    base = Path(tempfile.mkdtemp(prefix="mzd-sysinfo."))
    try:
        check(base)
    finally:
        shutil.rmtree(str(base))


def connected(base):
    text, log = run(base, "0.0.0.0 192.168.7.1 0.0.0.0 UG 0 0 0 wlan0\\n")
    rows = cells(text)
    assert rows["openssl"] == "OpenSSL 1.0.1c 10 May 2012"
    assert rows["curl"] == "curl 7.21 (arm) / libcurl"
    assert rows["curl` Protocols"] == "file ftp http"
    assert rows["zip"].startswith("This is Zip 3.0")
    assert rows["strace"] == "no output (exit 3)"
    assert rows["sqlite3"] == "BusyBox applet"
    assert rows["lua"].startswith("Lua 5.1.4")
    assert rows["Lua module `socket"] == "LuaSocket 2.0.2"
    assert rows["dnsmasq"] == "not installed"
    assert rows["bluetoothd"].endswith("version not queried")
    assert "started" not in log, "a daemon without a known version option must not be started"
    assert rows[f"{base}/opera"] == "Opera 12.10"
    assert rows[f"Version inside `{base}/lib/libcrypto.so.1.0.0"] == "OpenSSL 1.0.1u  22 Sep 2016"
    assert rows["s_client -tls1_2"] == "yes" and rows["s_client -tls1_1"] == "no"
    assert rows["AES-GCM ciphers"] == "2" and rows["SHA-256 digests"] == "yes"
    assert rows["libstdc++"] == f"{base}/lib/libstdc++.so.6.0.14"
    assert rows["Newest `GLIBCXX_` in `libstdc++.so.6"] == "GLIBCXX_3.4.14"
    assert rows["USB stick"] == "vfat, rw,noexec"
    assert rows["Default route"] == "wlan0"
    assert rows["Interfaces with an IPv4 address"].strip() == "wlan0"
    for host in ("github.com", "release-assets.githubusercontent.com"):
        assert rows[host] == "TLSv1.2; ECDHE-RSA-AES128-GCM-SHA256; HTTP/1.1 200 OK", rows[host]
        assert f"{host}:443" in log
    assert MAC not in text and "XX:XX:XX:XX:XX:XX" in text
    assert "192.168.7." not in text


def offline(base):
    text, log = run(base, "")
    assert cells(text)["Internet connection"].startswith("no default route")
    assert log == "", "nothing may be sent without a connection"


def policy_routed(base):
    text, log = run(base, "", {"FAKE_POLICY_ROUTES": "default via 192.168.7.1 dev wlan0 table 20\\n"})
    assert cells(text)["Default route"] == "wlan0"
    assert "github.com:443" in log
    assert "192.168.7." not in text


with_base(connected)
with_base(policy_routed)
with_base(offline)
print("SYSINFO_CONTRACT_PASSED")
