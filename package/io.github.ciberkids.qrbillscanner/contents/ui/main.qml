/*
 * QR-bill Scanner: a system-tray widget that starts and stops the qrbill-spp
 * user service (Eyoyo EY-017P scanner over Bluetooth SPP -> clipboard).
 *
 *   Left click    popup: state, scans, last scan, Start / Stop button
 *   Middle click  start / stop
 *   Right click   Start / Stop / Show log / Refresh
 *
 * The icon is hidden in the tray's "^" area while the service is stopped and
 * shown while it runs: start it from the app menu ("QR-bill Scanner") or the
 * "^" area, stop it here.
 *
 * Polling is read-only: every 2 s `systemctl --user show` plus the JSON status
 * file the service writes ($XDG_RUNTIME_DIR/qrbill-spp.status). The widget never
 * talks to Bluetooth itself. The service stops by itself after a few minutes
 * without a scanner, because its connection attempts can break the audio of
 * Bluetooth headset calls that start meanwhile.
 *
 * The widget alone (e.g. from the KDE Store) is not enough: without the qrbill-spp
 * unit it shows "Setup needed" and links to the install steps at
 * https://github.com/ciberkids/qrbill-scanner-plasma.
 */
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami
import org.kde.plasma.components as PlasmaComponents3
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as P5Support

PlasmoidItem {
    id: root

    readonly property string unit: "qrbill-spp.service"
    readonly property string probeCmd: "systemctl --user show -p LoadState -p ActiveState -p MainPID " + unit
        + " 2>/dev/null; echo ---; cat \"$XDG_RUNTIME_DIR/qrbill-spp.status\" 2>/dev/null"
    readonly property string iconName: "view-barcode-qr"
    readonly property string installUrl: "https://github.com/ciberkids/qrbill-scanner-plasma#install--update--remove"

    property string loadState: ""        // systemd LoadState: "not-found" = service not installed
    property string activeState: ""      // systemd ActiveState
    property int mainPid: 0
    property var st: ({})                // the service's status file
    property string op: ""               // "" | start | stop
    property string errorText: ""
    property bool probeRunning: false
    property real nowMs: Date.now()

    readonly property bool unitRunning: ["active", "activating", "reloading"].indexOf(activeState) >= 0
    readonly property bool missing: loadState === "not-found"
    // missing | connected | waiting | starting | stopping | stopped | failed
    readonly property string mode: {
        if (missing) return "missing";
        if (op === "start") return "starting";
        if (op === "stop" || activeState === "deactivating") return "stopping";
        if (unitRunning) {
            if (st.pid !== mainPid) return "starting";   // file still from an earlier run
            return st.state === "connected" ? "connected" : "waiting";
        }
        return activeState === "failed" ? "failed" : "stopped";
    }
    readonly property color badgeColor: ({
        connected: Kirigami.Theme.positiveTextColor,
        waiting: Kirigami.Theme.neutralTextColor,
        starting: Kirigami.Theme.neutralTextColor,
        stopping: Kirigami.Theme.neutralTextColor,
        failed: Kirigami.Theme.negativeTextColor,
        missing: Kirigami.Theme.negativeTextColor
    })[mode] || "transparent"
    readonly property var rows: buildRows(nowMs)
    onModeChanged: console.warn("qrbill: mode " + mode)

    Plasmoid.icon: iconName
    Plasmoid.status: (mode === "stopped" && !root.expanded) ? PlasmaCore.Types.PassiveStatus
                                                             : PlasmaCore.Types.ActiveStatus
    Plasmoid.busy: op !== ""

    toolTipMainText: "QR-bill Scanner — " + stateLabel()
    toolTipSubText: subtitle()

    onExpandedChanged: if (root.expanded) { nowMs = Date.now(); poll(); }

    // ------------------------------------------------------------- helpers
    function stateLabel() {
        return ({ missing: "Setup needed", connected: "Connected", waiting: "Waiting for the scanner", starting: "Starting…",
                  stopping: "Stopping…", stopped: "Stopped", failed: "Failed" })[mode];
    }

    function subtitle() {
        switch (mode) {
        case "missing": return "The qrbill-spp service is not installed. This widget only starts and stops it.";
        case "connected": return "Scans go straight to the clipboard: paste with Ctrl+V";
        case "waiting": return "Switch the scanner on (SPP mode)" + (st.give_up_at ? " · stops by itself in " + timeLeft() : "");
        case "failed": return "The service failed — see Show log";
        case "stopped":
            return (st.state === "stopped" && st.reason && st.reason !== "stopped" ? "Stopped by itself: " + st.reason + " · " : "")
                + "Scans do not reach the clipboard";
        }
        return "";
    }

    function pad(n) { return (n < 10 ? "0" : "") + n; }
    function hms(sec) { const t = new Date(sec * 1000); return pad(t.getHours()) + ":" + pad(t.getMinutes()) + ":" + pad(t.getSeconds()); }
    function timeLeft() {
        const s = Math.max(0, Math.round(st.give_up_at - nowMs / 1000));
        return Math.floor(s / 60) + ":" + pad(s % 60);
    }

    function buildRows(now) {
        const r = [];
        const running = mode === "connected" || mode === "waiting";
        if (mode === "connected" && st.since) r.push(["Connected", "since " + hms(st.since)]);
        if (mode === "waiting" && st.since) r.push(["Waiting", "since " + hms(st.since)]);
        if (mode === "waiting" && st.give_up_at) r.push(["Stops by itself", "in " + timeLeft() + " without a scanner"]);
        if (running && st.scans !== undefined) r.push(["Copied", st.scans + (st.scans === 1 ? " QR-bill" : " QR-bills") + " this session"]);
        if (st.last_scan && (running || mode === "stopped")) {
            const ls = st.last_scan;
            const what = ({ ok: "", skip: "  (ignored: not a QR-bill)", error: "  (NOT copied)" })[ls.result] || "";
            r.push(["Last scan", hms(ls.at) + " — " + ls.summary + what]);
        }
        if (st.mac) r.push(["Scanner", st.mac + (st.channel ? ", RFCOMM channel " + st.channel : "")]);
        r.push(["Service", unit.replace(".service", "") + " " + (missing ? "not installed" : (activeState || "unknown"))]);
        return r;
    }

    function shq(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'"; }

    // ------------------------------------------------------------- state
    function poll() {
        if (probeRunning) return;
        probeRunning = true;
        exec.run(probeCmd, function (out) {
            probeRunning = false;
            const parts = out.split("---\n");
            for (const line of (parts[0] || "").split("\n")) {
                const i = line.indexOf("=");
                if (i < 0) continue;
                const k = line.slice(0, i), v = line.slice(i + 1).trim();
                if (k === "LoadState") loadState = v;
                else if (k === "ActiveState") activeState = v;
                else if (k === "MainPID") mainPid = parseInt(v) || 0;
            }
            let s = {};
            try { s = JSON.parse((parts[1] || "").trim() || "{}"); } catch (e) {}
            st = s;
            if (mode === "connected") errorText = "";
        });
    }

    // ------------------------------------------------------------- actions
    function startService() {
        if (op !== "") return;
        op = "start";
        errorText = "";
        exec.run("systemctl --user start " + unit, function (out, code, err) {
            op = "";
            if (code !== 0) errorText = "Could not start " + unit + (err ? ": " + err.trim() : "");
            poll();
        });
    }

    function stopService() {
        if (op !== "") return;
        op = "stop";
        exec.run("systemctl --user stop " + unit, function (out, code, err) {
            op = "";
            errorText = code === 0 ? "" : "Could not stop " + unit + (err ? ": " + err.trim() : "");
            poll();
        });
    }

    function toggle() { if (missing) return; if (unitRunning) stopService(); else startService(); }

    function showLog() {
        exec.run("konsole --hold -e journalctl --user -u " + unit + " -n 50 -f >/dev/null 2>&1 &", null);
    }

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: "Start scanner"
            icon.name: "media-playback-start"
            visible: root.op === "" && !root.unitRunning && !root.missing
            onTriggered: root.startService()
        },
        PlasmaCore.Action {
            text: "Open install instructions"
            icon.name: "help-contents"
            visible: root.missing
            onTriggered: Qt.openUrlExternally(root.installUrl)
        },
        PlasmaCore.Action {
            text: "Stop scanner"
            icon.name: "media-playback-stop"
            visible: root.op === "" && root.unitRunning
            onTriggered: root.stopService()
        },
        PlasmaCore.Action {
            isSeparator: true
        },
        PlasmaCore.Action {
            text: "Show log"
            icon.name: "utilities-log-viewer"
            onTriggered: root.showLog()
        },
        PlasmaCore.Action {
            text: "Refresh"
            icon.name: "view-refresh"
            onTriggered: root.poll()
        }
    ]

    // ------------------------------------------------------------- plumbing
    P5Support.DataSource {
        id: exec
        engine: "executable"
        connectedSources: []
        property var callbacks: ({})
        property int seq: 0
        readonly property int slots: 32

        // Source names come from a fixed ring of slots, never a fresh name per call.
        // DataSource.data is a QQmlPropertyMap: it never drops a key, and every new key
        // rebuilds its meta-object over all the old ones. A unique name per poll grew
        // plasmashell to a pegged core and 1.8 GB in 3.5 days. A slot comes round again
        // only after `slots` more calls, long after the engine has removed the finished
        // source, and a slot still in flight is skipped.
        function run(cmd, cb) {
            for (let i = 0; i < slots; ++i) {
                seq = (seq + 1) % slots;
                const src = cmd + " #qrbill" + seq;
                if (src in callbacks) continue;
                callbacks[src] = cb || null;
                connectSource(src);
                return;
            }
            console.warn("qrbill: all " + slots + " slots busy for: " + cmd);
        }

        onNewData: (sourceName, data) => {
            const cb = callbacks[sourceName];
            delete callbacks[sourceName];
            disconnectSource(sourceName);
            if (cb) cb(data["stdout"] || "", data["exit code"], data["stderr"] || "");
        }
    }

    Timer {
        interval: 2000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.poll()
    }

    Timer {                                             // live countdown while the popup is open
        interval: 1000
        running: root.expanded && root.mode === "waiting"
        repeat: true
        onTriggered: root.nowMs = Date.now()
    }

    // ------------------------------------------------------------- tray icon
    compactRepresentation: MouseArea {
        id: compact
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        hoverEnabled: true
        onClicked: mouse => {
            if (mouse.button === Qt.MiddleButton) root.toggle();
            else root.expanded = !root.expanded;
        }

        Kirigami.Icon {
            anchors.fill: parent
            source: root.iconName
            active: compact.containsMouse
            opacity: root.mode === "stopped" ? 0.5 : 1
        }

        Rectangle {                                     // status dot: green connected, amber waiting, red failed
            id: badge
            visible: root.mode !== "stopped"
            width: Math.max(6, Math.round(Math.min(compact.width, compact.height) * 0.42))
            height: width
            radius: width / 2
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            color: root.badgeColor
            border.width: Math.max(1, Math.round(width / 7))
            border.color: Kirigami.Theme.backgroundColor

            SequentialAnimation {
                running: root.mode === "waiting" || root.mode === "starting" || root.mode === "stopping"
                loops: Animation.Infinite
                NumberAnimation { target: badge; property: "opacity"; to: 0.25; duration: 800; easing.type: Easing.InOutQuad }
                NumberAnimation { target: badge; property: "opacity"; to: 1; duration: 800; easing.type: Easing.InOutQuad }
                onStopped: badge.opacity = 1
            }
        }
    }

    // ------------------------------------------------------------- popup
    fullRepresentation: PlasmaExtras.Representation {
        Layout.minimumWidth: Kirigami.Units.gridUnit * 20
        Layout.preferredWidth: Kirigami.Units.gridUnit * 24
        Layout.minimumHeight: body.implicitHeight + Kirigami.Units.largeSpacing * 2
        Layout.preferredHeight: Layout.minimumHeight
        collapseMarginsHint: false

        header: PlasmaExtras.PlasmoidHeading {
            RowLayout {
                anchors.fill: parent
                spacing: Kirigami.Units.largeSpacing

                Kirigami.Icon {
                    source: root.iconName
                    Layout.preferredWidth: Kirigami.Units.iconSizes.medium
                    Layout.preferredHeight: Kirigami.Units.iconSizes.medium
                }
                ColumnLayout {
                    spacing: 0
                    Layout.fillWidth: true
                    PlasmaExtras.Heading {
                        level: 3
                        text: "QR-bill Scanner — " + root.stateLabel()
                        Layout.fillWidth: true
                    }
                    PlasmaComponents3.Label {
                        text: root.subtitle()
                        visible: text !== ""
                        opacity: 0.7
                        wrapMode: Text.WordWrap
                        Layout.fillWidth: true
                    }
                }
            }
        }

        ColumnLayout {
            id: body
            anchors.fill: parent
            spacing: Kirigami.Units.smallSpacing

            Repeater {
                model: root.rows
                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing
                    PlasmaComponents3.Label {
                        text: modelData[0]
                        opacity: 0.7
                        horizontalAlignment: Text.AlignRight
                        Layout.preferredWidth: Kirigami.Units.gridUnit * 7
                        Layout.alignment: Qt.AlignTop
                    }
                    PlasmaComponents3.Label {
                        text: modelData[1]
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        Layout.fillWidth: true
                    }
                }
            }

            PlasmaComponents3.Button {
                text: "Open install instructions"
                icon.name: "help-contents"
                visible: root.missing
                onClicked: Qt.openUrlExternally(root.installUrl)
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: Kirigami.Units.smallSpacing
            }

            PlasmaComponents3.Button {
                visible: !root.missing
                text: root.unitRunning ? "Stop scanner" : "Start scanner"
                icon.name: root.unitRunning ? "media-playback-stop" : "media-playback-start"
                enabled: root.op === ""
                onClicked: root.toggle()
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: Kirigami.Units.smallSpacing
            }

            PlasmaComponents3.Label {
                text: root.errorText
                visible: text !== ""
                color: Kirigami.Theme.negativeTextColor
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
                Layout.topMargin: Kirigami.Units.smallSpacing
            }

            Item { Layout.fillHeight: true }

            PlasmaComponents3.Label {
                text: "Middle-click the icon to start or stop. It hides in the tray's ^ area while stopped."
                opacity: 0.6
                font: Kirigami.Theme.smallFont
                wrapMode: Text.WordWrap
                Layout.fillWidth: true
            }
        }
    }
}
