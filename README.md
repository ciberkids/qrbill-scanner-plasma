# QR-bill Scanner (Plasma 6 tray widget)

Starts and stops the `qrbill-spp` systemd user service, which receives Swiss QR-bill scans from an
Eyoyo EY-017P over Bluetooth SPP and puts them on the clipboard (`~/Claude/UbsEBanking/tools/qrbill-spp.py`).

## Why on demand
While the scanner is off, the service retries the connection every ~20 s, and each attempt pages the
radio for ~5 s. On this laptop's Intel AX211, a page that fails while a Bluetooth headset sets up call
audio leaves the call silent in both directions. Details:
`~/Claude/PcHealth/documents/2026-12-10-jabra-hfp-silence/`.

So the service:
- is **not** enabled at login;
- runs only when you start it;
- stops by itself after 5 minutes without a connected scanner (`--give-up`), or at the first failed
  attempt after the laptop wakes from sleep, with a notification.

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

## How it works
The widget polls `systemctl --user show qrbill-spp` and reads `$XDG_RUNTIME_DIR/qrbill-spp.status`
(JSON written by the service) every 2 s. It never talks to Bluetooth itself.

## Install / update / remove
```
./install.sh --restart-plasma   # widget + app-menu entry, enabled in the tray; restarts plasmashell
./uninstall.sh                  # removes widget + menu entry, leaves the service alone
```
After changing the QML, re-run `./install.sh --restart-plasma`: Plasma keeps the old QML cached
until plasmashell restarts. Fedora hides QML warnings. To see them, test with:
`QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES='qml=true;js=true;default=true' QT_QPA_PLATFORM=offscreen plasmawindowed org.local.qrbillscanner`.
