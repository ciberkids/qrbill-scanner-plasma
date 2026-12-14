# QR-bill Scanner (Plasma 6 tray widget + Bluetooth SPP service)

Receive Swiss QR-bill scans from an Eyoyo EY-017P over Bluetooth and put the exact text on the
clipboard, ready to paste (Ctrl+V) into an e-banking QR-bill field. Written for UBS e-banking.

Two parts:
- **`service/qrbill-spp.py`**: the `qrbill-spp` systemd user service. It connects to the scanner
  over Bluetooth SPP (serial) and copies each scan to the clipboard with `wl-copy`.
- **`package/`**: a Plasma 6 system-tray widget that starts and stops the service and shows its state.

## Why SPP, not keyboard mode
In HID (keyboard) mode the scanner types each CR+LF inside the QR code as two Enter keys. The bank
then receives doubled line breaks and rejects the bill (HTTP 422). In SPP mode the scanner sends
the raw bytes, and the service hands them over unchanged.

## Why on demand
While the scanner is off, the service retries the connection, and each attempt pages the radio for
~5 s. On an Intel AX211, a page that fails while a Bluetooth headset sets up call audio leaves the
call silent in both directions.

So the service:
- is **not** enabled at login;
- runs only when you start it;
- stops by itself after 5 minutes without a connected scanner (`--give-up`), or at the first failed
  attempt after the laptop wakes from sleep, with a notification.

## Requirements
Plasma 6 on Wayland, BlueZ, Python 3, `wl-copy` (wl-clipboard) and `notify-send` (libnotify).

## Set up the scanner
1. Scan "Bluetooth SPP Pairing Mode" in the EY-017P manual (p. 12).
2. Pair and trust it, e.g. `bluetoothctl` → `scan on`, then `pair <addr>` and `trust <addr>`. It
   shows up as `EY-017P`. The scanner has a different Bluetooth address in each mode; pair the
   one that offers the Serial Port Profile.
3. Check which scanner the service will use: `~/.local/bin/qrbill-spp --find` (after installing).

The service picks the paired device named `EY-0…` that offers the Serial Port Profile. To choose
another one, install with `--mac <addr>`, or set `QRBILL_SPP_MAC` in `~/.config/qrbill-spp/env`.
Detection only reads BlueZ's device list and never contacts a device.

To go back to normal keyboard mode, scan "Bluetooth HID Pairing Mode".

## Install / update / remove
```
./install.sh --service --restart-plasma   # service + widget + app-menu entry; restarts plasmashell
./install.sh --service --mac AA:BB:CC:DD:EE:FF   # same, with a fixed scanner address
./install.sh --restart-plasma             # widget + menu entry only (service already installed)
./uninstall.sh                            # removes widget + menu entry, leaves the service alone
./uninstall.sh --service                  # also stops and removes the service (keeps ~/.config/qrbill-spp)
```
Files installed: `~/.local/bin/qrbill-spp`, `~/.config/systemd/user/qrbill-spp.service`, the
widget under `~/.local/share/plasma/plasmoids/` and the app-menu entry. The unit is not enabled.

Version 1.1 renamed the widget id from `org.local.qrbillscanner` to
`io.github.ciberkids.qrbillscanner`. `install.sh` moves the tray entry to the new id and removes
the old widget and menu entry.

### Widget from the KDE Store
The widget alone, from Plasma's **Get New Widgets**, only starts and stops the service. Without
the service it shows **Setup needed** with a link here: run `./install.sh --service`, which keeps
the installed widget. To build the `.plasmoid` file that the store gets: `./build-plasmoid.sh`
(writes `dist/`).

## Use
- **Start:** the app-menu entry "QR-bill Scanner", or the icon in the tray's ^ area.
- **Tray icon while running:**
  - amber pulsing dot: waiting for the scanner. Switch it on in SPP mode.
  - green dot: connected. Each scan is copied to the clipboard.
- **Left click:** popup with state, the countdown to the automatic stop, scans this session, the last
  scan, and a Start/Stop button.
- **Middle click:** start or stop.
- **Right click:** Start / Stop / Show log / Refresh.
- **Stop:** the icon goes back into the ^ area.

To keep the icon always visible: Configure System Tray → Entries → QR-bill Scanner → "Always shown".

From a terminal: `systemctl --user start qrbill-spp`, `systemctl --user stop qrbill-spp`, and
`journalctl --user -u qrbill-spp -f` for the log. `qrbill-spp --help` lists the options.

## How it works
The service writes its state as JSON to `$XDG_RUNTIME_DIR/qrbill-spp.status`. The widget polls
`systemctl --user show qrbill-spp` and reads that file every 2 s. It never talks to Bluetooth itself.

## Developing the widget
After changing the QML, re-run `./install.sh --restart-plasma`: Plasma keeps the old QML cached
until plasmashell restarts. Fedora hides QML warnings. To see them, test with:
`QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES='qml=true;js=true;default=true' QT_QPA_PLATFORM=offscreen plasmawindowed io.github.ciberkids.qrbillscanner`.

## License
GPL-2.0-or-later, see [LICENSE](LICENSE).
