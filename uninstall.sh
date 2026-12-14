#!/bin/sh
# Remove the QR-bill Scanner widget and app-menu entry. The qrbill-spp service itself is left alone.
set -eu
PLUGIN=org.local.qrbillscanner
APPDIR=${XDG_DATA_HOME:-$HOME/.local/share}/applications
rm -f "$APPDIR/$PLUGIN.desktop" && echo "==> removed $APPDIR/$PLUGIN.desktop"
command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 >/dev/null 2>&1 || true
if kpackagetool6 -t Plasma/Applet -s "$PLUGIN" >/dev/null 2>&1; then
    kpackagetool6 -t Plasma/Applet -r "$PLUGIN" >/dev/null && echo "==> removed the Plasma widget $PLUGIN"
fi
echo "==> restart Plasma to drop it from the tray: systemctl --user restart plasma-plasmashell.service"
