#!/bin/sh
# qrbill-scanner-plasma installer (user only, no root).
#
#   ./install.sh                  Plasma widget + app-menu entry, widget enabled in the system tray
#   ./install.sh --restart-plasma also restart plasmashell (needed once so the tray shows a new widget,
#                                 and after an upgrade so the new QML runs)
#
# The widget controls the systemd user unit qrbill-spp.service, which must exist
# (~/.config/systemd/user/qrbill-spp.service). The unit should NOT be enabled: it runs on demand.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
PLUGIN=org.local.qrbillscanner
APPDIR=${XDG_DATA_HOME:-$HOME/.local/share}/applications
UNIT=qrbill-spp.service

restart=0
for a in "$@"; do
    case "$a" in
        --restart-plasma) restart=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

say() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

systemctl --user cat "$UNIT" >/dev/null 2>&1 || warn "$UNIT not found: the widget will show it as stopped and Start will fail"
case "$(systemctl --user is-enabled "$UNIT" 2>/dev/null || true)" in
    enabled) warn "$UNIT is enabled (starts with the session); for on-demand use: systemctl --user disable $UNIT" ;;
esac

mkdir -p "$APPDIR"
install -m 644 "$here/share/applications/$PLUGIN.desktop" "$APPDIR/$PLUGIN.desktop"
say "installed app-menu entry $APPDIR/$PLUGIN.desktop"
command -v kbuildsycoca6 >/dev/null 2>&1 && kbuildsycoca6 >/dev/null 2>&1 || true

restart_needed=0
command -v kpackagetool6 >/dev/null 2>&1 || { warn "kpackagetool6 not found; widget not installed"; exit 0; }
if kpackagetool6 -t Plasma/Applet -s "$PLUGIN" >/dev/null 2>&1; then
    kpackagetool6 -t Plasma/Applet -u "$here/package/$PLUGIN" >/dev/null
    say "upgraded the Plasma widget $PLUGIN (new QML runs after a plasmashell restart)"
    restart_needed=1
else
    kpackagetool6 -t Plasma/Applet -i "$here/package/$PLUGIN" >/dev/null
    say "installed the Plasma widget $PLUGIN"
fi

# Enable it in every system tray (extraItems + knownItems), like Configure System Tray → Entries.
script='var n=0; var ps=panels(); for (var i=0;i<ps.length;i++){ var ws=ps[i].widgets("org.kde.plasma.systemtray");
  for (var j=0;j<ws.length;j++){ var w=ws[j]; w.currentConfigGroup=["General"];
    var keys=["extraItems","knownItems"]; for (var k=0;k<keys.length;k++){ var v=w.readConfig(keys[k],[]);
      if (typeof v==="string") v=v?v.split(","):[]; if (v.indexOf("'$PLUGIN'")<0){ v.push("'$PLUGIN'"); n++; }
      w.writeConfig(keys[k],v); } w.reloadConfig(); } } print(n);'
added=$(busctl --user call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s "$script" 2>/dev/null |
        sed -E 's/^s "?([0-9]*)"?$/\1/') || added=""
case "$added" in
    "") warn "could not reach plasmashell; add 'QR-bill Scanner' via Configure System Tray → Entries" ;;
    0) say "already enabled in the system tray" ;;
    *) say "enabled in the system tray"; restart_needed=1 ;;
esac

if [ "$restart" = 1 ]; then
    say "restarting plasmashell"
    systemctl --user restart plasma-plasmashell.service
elif [ "$restart_needed" = 1 ]; then
    say "restart Plasma to show/load the widget: systemctl --user restart plasma-plasmashell.service"
    say "(or re-run with --restart-plasma)"
fi
