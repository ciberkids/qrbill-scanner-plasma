#!/bin/sh
# qrbill-scanner-plasma installer (user only, no root).
#
#   ./install.sh                  Plasma widget + app-menu entry, widget enabled in the system tray
#   ./install.sh --service        also the qrbill-spp user service: script to ~/.local/bin/qrbill-spp,
#                                 unit to ~/.config/systemd/user (not enabled: it runs on demand)
#   ./install.sh --mac ADDR       with --service: store the scanner's SPP address in
#                                 ~/.config/qrbill-spp/env (default: the paired SPP device named "EY-0…")
#   ./install.sh --restart-plasma also restart plasmashell (needed once so the tray shows a new widget,
#                                 and after an upgrade so the new QML runs)
#
# The widget controls the systemd user unit qrbill-spp.service. The unit should NOT be
# enabled: it runs on demand.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
PLUGIN=io.github.ciberkids.qrbillscanner
LEGACY=org.local.qrbillscanner    # the widget id before 1.1; install.sh migrates from it
APPDIR=${XDG_DATA_HOME:-$HOME/.local/share}/applications
CONFIG=${XDG_CONFIG_HOME:-$HOME/.config}
BINDIR=$HOME/.local/bin
UNIT=qrbill-spp.service

restart=0
service=0
mac=""
while [ $# -gt 0 ]; do
    case "$1" in
        --restart-plasma) restart=1 ;;
        --service) service=1 ;;
        --mac) [ $# -ge 2 ] || { echo "--mac needs an address" >&2; exit 2; }; mac=$2; shift ;;
        --mac=*) mac=${1#--mac=} ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done
if [ -n "$mac" ]; then
    [ "$service" = 1 ] || { echo "--mac only applies together with --service" >&2; exit 2; }
    echo "$mac" | grep -Eq '^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$' || { echo "not a Bluetooth address: $mac" >&2; exit 2; }
fi

say() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }

if [ "$service" = 1 ]; then
    command -v wl-copy >/dev/null 2>&1 || warn "wl-copy not found (package wl-clipboard): scans cannot reach the clipboard"
    command -v notify-send >/dev/null 2>&1 || warn "notify-send not found (package libnotify): no notifications"
    mkdir -p "$BINDIR" "$CONFIG/systemd/user"
    install -m 755 "$here/service/qrbill-spp.py" "$BINDIR/qrbill-spp"
    say "installed the service script $BINDIR/qrbill-spp"
    [ -e "$CONFIG/systemd/user/$UNIT" ] && was=" (replacing the previous unit)" || was=""
    install -m 644 "$here/service/$UNIT" "$CONFIG/systemd/user/$UNIT"
    say "installed the user unit $CONFIG/systemd/user/$UNIT$was"
    if [ -n "$mac" ]; then
        mkdir -p "$CONFIG/qrbill-spp"
        printf 'QRBILL_SPP_MAC=%s\n' "$mac" > "$CONFIG/qrbill-spp/env"
        say "stored the scanner address in $CONFIG/qrbill-spp/env"
    fi
    systemctl --user daemon-reload || warn "systemctl --user daemon-reload failed"
    # Which scanner the service will use. Reads BlueZ's device list only; contacts nothing.
    if found=$( (set -a; [ -r "$CONFIG/qrbill-spp/env" ] && . "$CONFIG/qrbill-spp/env"; python3 "$BINDIR/qrbill-spp" --find) 2>&1); then
        say "the service will use the scanner at $found"
    else
        warn "$found"
    fi
fi

systemctl --user cat "$UNIT" >/dev/null 2>&1 || warn "$UNIT not found: the widget will show it as stopped and Start will fail (install it with --service)"
case "$(systemctl --user is-enabled "$UNIT" 2>/dev/null || true)" in
    enabled) warn "$UNIT is enabled (starts with the session); for on-demand use: systemctl --user disable $UNIT" ;;
esac

mkdir -p "$APPDIR"
install -m 644 "$here/share/applications/$PLUGIN.desktop" "$APPDIR/$PLUGIN.desktop"
say "installed app-menu entry $APPDIR/$PLUGIN.desktop"
if [ -e "$APPDIR/$LEGACY.desktop" ]; then
    rm -f "$APPDIR/$LEGACY.desktop"
    say "removed the old app-menu entry $APPDIR/$LEGACY.desktop"
fi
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

# Enable it in every system tray (extraItems + knownItems), like Configure System Tray → Entries,
# and swap the legacy id for the new one in all four lists, so a widget set to "Always shown"
# or "Hidden" keeps that choice. Through plasmashell, because it overwrites hand edits.
script='var n=0; var ps=panels(); for (var i=0;i<ps.length;i++){ var ws=ps[i].widgets("org.kde.plasma.systemtray");
  for (var j=0;j<ws.length;j++){ var w=ws[j]; w.currentConfigGroup=["General"];
    var keys=["extraItems","knownItems","shownItems","hiddenItems"]; for (var k=0;k<keys.length;k++){ var v=w.readConfig(keys[k],[]);
      if (typeof v==="string") v=v?v.split(","):[]; var out=[];
      for (var x=0;x<v.length;x++){ var e=(v[x]==="'$LEGACY'")?"'$PLUGIN'":v[x]; if (out.indexOf(e)<0) out.push(e); }
      if (k<2 && out.indexOf("'$PLUGIN'")<0) out.push("'$PLUGIN'");
      if (out.join(",")!==v.join(",")){ w.writeConfig(keys[k],out); n++; } } w.reloadConfig(); } } print(n);'
added=$(busctl --user call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s "$script" 2>/dev/null |
        sed -E 's/^s "?([0-9]*)"?$/\1/') || added=""
case "$added" in
    "") warn "could not reach plasmashell; add 'QR-bill Scanner' via Configure System Tray → Entries" ;;
    0) say "already enabled in the system tray" ;;
    *) say "enabled in the system tray"; restart_needed=1 ;;
esac
# Upgrade from a version before 1.1: the tray now lists the new id, so the old widget can go.
if kpackagetool6 -t Plasma/Applet -s "$LEGACY" >/dev/null 2>&1; then
    kpackagetool6 -t Plasma/Applet -r "$LEGACY" >/dev/null && say "removed the old widget $LEGACY"
    restart_needed=1
fi

if [ "$restart" = 1 ]; then
    say "restarting plasmashell"
    systemctl --user restart plasma-plasmashell.service
elif [ "$restart_needed" = 1 ]; then
    say "restart Plasma to show/load the widget: systemctl --user restart plasma-plasmashell.service"
    say "(or re-run with --restart-plasma)"
fi
