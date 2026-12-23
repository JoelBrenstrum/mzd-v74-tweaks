# 🔄 Update Installer

*Part of [All Tweaks](Tweaks) (Tools)* · Version **1.0.0** · Firmware **any**

Checks for a newer MZD Tweaks release over the car's own Wi-Fi and downloads it to your USB drive, without a computer.

> [!NOTE]
> Not yet tested in a vehicle. If your car's software cannot make the secure connection GitHub requires, the tool shows **Unavailable** with the reason; update the USB drive on a computer instead.

## ⚙️ Settings

- **Repository**: the GitHub repository to update from. The official one is built in; you can add others below.
- **Action**: **Download if newer** (default), **Only check**, or **Replace even if older** to switch to a repository with an older version.

### Adding a repository

Create two files with the same name in `user/update-installer/sources/` on the USB drive:

- `<name>.conf` with one line: `repository=<owner>/<repository>`
- `<name>.pem`: the public key from the owner of that repository

> [!WARNING]
> Releases run with full access to your car. Add only a repository you trust.

## 🚀 How to Run

1. In the car settings, join a Wi-Fi network or a phone hotspot (2.4 GHz).
2. In the installer, select **Tools > Update Installer** and select **Run**.
3. When it reports that the new version is ready, select **Exit**. The installer applies the update and opens again. Keep the USB drive plugged in until it does.

## 📂 Notes

- Only the installer on the USB drive is updated. Installed tweaks stay as they are; update them from the menu afterwards.
- Your settings, scripts, backups and reports on the USB drive are kept. The previous version stays in `update/old/`.
- Every download must carry a valid release signature. Without one, nothing is changed.
- If the power fails during the update, it continues the next time you plug the USB drive in.
- Wireless Android Auto or CarPlay can keep the car's Wi-Fi busy. Disconnect it if the car has no internet connection.

## 🙏 Credits and License

- License: CC BY-NC-SA 4.0 (non-commercial use only).
