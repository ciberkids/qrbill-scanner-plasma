#!/bin/sh
# Remove the QR-bill Scanner widget and app-menu entry.
#
#   ./uninstall.sh            the widget and menu entry only; the qrbill-spp service is left alone
#   ./uninstall.sh --service  also stop the service and remove its script and unit
#                             (the scanner address in ~/.config/qrbill-spp/env is kept)
set -eu
PLUGIN=io.github.ciberkids.qrbillscanner
LEGACY=org.local.qrbillscanner    # the widget id before 1.1
APPDIR=${XDG_DATA_HOME:-$HOME/.local/share}/applications
CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}
UNIT=qrbill-spp.service

service=0
for a in "$@"; do
    case "$a" in
        --service) service=1 ;;
        -h|--help) sed -n '2,6p' "$0"; exit 0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

rm -f "$APPDIR/$PLUGIN.desktop" "$APPDIR/$LEGACY.desktop" && echo "==> removed $APPDIR/$PLUGIN.desktop"
command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 >/dev/null 2>&1 || true
for p in "$PLUGIN" "$LEGACY"; do
    if kpackagetool6 -t Plasma/Applet -s "$p" >/dev/null 2>&1; then
        kpackagetool6 -t Plasma/Applet -r "$p" >/dev/null && echo "==> removed the Plasma widget $p"
    fi
done

if [ "$service" = 1 ]; then
    systemctl --user stop "$UNIT" 2>/dev/null || true
    rm -f "$CONFIG/systemd/user/$UNIT" "$HOME/.local/bin/qrbill-spp"
    systemctl --user daemon-reload || true
    echo "==> removed the service ($UNIT and ~/.local/bin/qrbill-spp)"
fi
echo "==> restart Plasma to drop it from the tray: systemctl --user restart plasma-plasmashell.service"
