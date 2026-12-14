#!/usr/bin/env python3
"""Receive Swiss QR-bill scans from an Eyoyo EY-017 in Bluetooth SPP mode
and put the exact text on the clipboard, ready to paste (Ctrl+V) into an
e-banking QR-bill field (written for UBS e-banking).

Why: in HID (keyboard) mode the scanner types each CR+LF inside the QR as
two Enter keys, so the bank receives doubled line breaks and answers 422.
In SPP mode the scanner sends the raw bytes instead, and this script hands
them over unchanged.

Usage:
    qrbill-spp                  # find the scanner, auto-detect the RFCOMM channel
    qrbill-spp --find           # only print the scanner address it would use, then exit
    qrbill-spp --mac AA:BB:CC:DD:EE:FF --channel 1   # skip both detections
    qrbill-spp --show           # also print each scan with \\r \\n visible

Which scanner: --mac, else $QRBILL_SPP_MAC (install.sh --mac writes it to
~/.config/qrbill-spp/env, which the unit loads), else the one paired BlueZ
device whose name matches --name (default "EY-0") and that offers the Serial
Port Profile. Pair it once first, in SPP mode, e.g. with bluetoothctl.
Detection reads BlueZ's device list only; it never contacts a device.

Scanner side: scan "Bluetooth SPP Pairing Mode" (EY-017P manual p. 12).
To go back to normal keyboard mode, scan "Bluetooth HID Pairing Mode".
The scanner shows up in BlueZ with a different address per mode.

Runs ON DEMAND as the systemd user service qrbill-spp.service (installed by
`install.sh --service`), started and stopped from the "QR-bill Scanner" tray
widget or app-menu entry:
    systemctl --user start qrbill-spp        # start receiving scans
    systemctl --user stop qrbill-spp         # stop
    journalctl --user -u qrbill-spp -f       # follow the log

Why on demand: while the scanner is off, every connection attempt pages the
radio for ~5 s. On an Intel AX211, a page that fails while a Bluetooth headset
sets up its call audio (eSCO) leaves the adapter's USB voice channel on alt
setting 0, so the call is silent both ways. So this does not run all day, and
it stops by itself after --give-up minutes without a scanner.

The tray widget reads $XDG_RUNTIME_DIR/qrbill-spp.status (JSON, written here).
"""

import argparse
import errno
import fcntl
import json
import os
import signal
import socket
import subprocess
import sys
import time

SPP_UUID = "00001101-0000-1000-8000-00805f9b34fb"  # Bluetooth Serial Port Profile
DEFAULT_NAME = "EY-0"  # Eyoyo EY-0xx scanners
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
STATUS_PATH = os.path.join(RUNTIME_DIR, "qrbill-spp.status")
# Errors meaning "the scanner is not reachable at all", as opposed to
# "reachable, but nothing listens on this channel" (ECONNREFUSED).
UNREACHABLE = {errno.EHOSTDOWN, errno.EHOSTUNREACH, errno.ETIMEDOUT, errno.ENODEV}


def connect(mac, channel, timeout=8.0):
    s = socket.socket(socket.AF_BLUETOOTH, socket.SOCK_STREAM, socket.BTPROTO_RFCOMM)
    s.settimeout(timeout)
    try:
        s.connect((mac, channel))
    except BaseException:
        s.close()
        raise
    s.settimeout(None)
    return s


def find_channel(mac):
    """Try RFCOMM channels 1..30; return (socket, channel) or raise OSError."""
    last = None
    for ch in range(1, 31):
        try:
            return connect(mac, ch), ch
        except TimeoutError as e:
            raise OSError(errno.ETIMEDOUT, "scanner not reachable") from e
        except OSError as e:
            if e.errno in UNREACHABLE:
                raise
            last = e  # refused: try the next channel
    raise last or OSError(errno.ECONNREFUSED, "no RFCOMM channel accepted")


def bluez_connected(mac, adapter="hci0"):
    """Ask BlueZ whether the scanner's link is up. When the scanner sleeps,
    BlueZ sees the link drop but the RFCOMM socket may never report it, so
    a blocking read would wait forever. Unknown answers count as "up"."""
    path = f"/org/bluez/{adapter}/dev_{mac.replace(':', '_')}"
    try:
        r = subprocess.run(["busctl", "--system", "get-property", "org.bluez", path,
                            "org.bluez.Device1", "Connected"],
                           capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return True
    return not (r.returncode == 0 and r.stdout.strip() == "b false")


def paired_spp_devices():
    """[(address, name)] for every paired BlueZ device that offers the Serial
    Port Profile. Reads BlueZ's object list only: no device is contacted."""
    r = subprocess.run(["busctl", "--system", "--json=short", "call", "org.bluez", "/",
                        "org.freedesktop.DBus.ObjectManager", "GetManagedObjects"],
                       capture_output=True, text=True, timeout=10)
    if r.returncode != 0:
        raise OSError(errno.ENODEV, f"cannot read BlueZ devices: {r.stderr.strip() or 'busctl failed'}")
    found = []
    for ifaces in json.loads(r.stdout)["data"][0].values():
        dev = ifaces.get("org.bluez.Device1")
        if not dev:
            continue
        prop = lambda k, default=None: dev.get(k, {}).get("data", default)  # noqa: E731
        if prop("Paired") and SPP_UUID in prop("UUIDs", []):
            found.append((prop("Address"), prop("Alias") or prop("Name") or "?"))
    return sorted(found)


def find_scanner(name):
    """The address of the one paired SPP device whose name starts with `name`."""
    devices = paired_spp_devices()
    matches = [d for d in devices if d[1].startswith(name)]
    if len(matches) == 1:
        return matches[0][0]
    if matches:
        listing = ", ".join(f"{a} ({n})" for a, n in matches)
        raise LookupError(f"several paired SPP devices named {name}…: {listing}; pick one with --mac")
    others = ", ".join(f"{a} ({n})" for a, n in devices) or "none"
    raise LookupError(f"no paired SPP device named {name}… (paired SPP devices: {others}). "
                      "Pair the scanner in SPP mode first, or give --mac / QRBILL_SPP_MAC")


def read_scans(sock, gap, alive=None, check=5.0):
    """Yield one bytes object per scan. A scan ends when no byte arrives
    for `gap` seconds: the end character can't delimit, because the QR
    data itself contains CR and LF. While idle, call alive() every `check`
    seconds and stop when it says the link is gone."""
    buf = bytearray()
    while True:
        sock.settimeout(gap if buf else check)
        try:
            chunk = sock.recv(4096)
        except TimeoutError:
            if buf:
                yield bytes(buf)
                buf.clear()
            elif alive is not None and not alive():
                return  # link dropped (scanner asleep or off)
            continue
        if not chunk:  # scanner disconnected
            if buf:
                yield bytes(buf)
            return
        buf += chunk


def decode(raw):
    try:
        return raw.decode("utf-8")  # Swiss QR-bills are UTF-8
    except UnicodeDecodeError:
        return raw.decode("cp1252", errors="replace")


def prepare(raw):
    """Return (text, summary, warning). Only the scanner's end character
    (trailing CR/LF/TAB) is removed; everything else is kept byte for byte."""
    text = decode(raw).rstrip("\r\n\t")
    lines = text.splitlines()
    if not lines or lines[0] != "SPC":
        return text, "Not a QR-bill (doesn't start with SPC)", "not-qrbill"
    creditor = lines[5] if len(lines) > 5 else "?"
    amount = lines[18] if len(lines) > 18 and lines[18] else "(no amount)"
    currency = lines[19] if len(lines) > 19 else ""
    warning = None
    if "EPD" not in lines:
        warning = "no EPD trailer: the scan may be incomplete"
    elif "\r\n\r\n\r\n" in text and lines[1] == "":
        warning = "line breaks look doubled"
    return text, f"{creditor} – {amount} {currency}".strip(), warning


def to_clipboard(text):
    subprocess.run(["wl-copy"], input=text.encode("utf-8"), check=True)


def notify(title, body=""):
    subprocess.run(["notify-send", "-a", "QR-bill scanner", title, body], check=False)


def handle(raw, deliver, announce, show=False):
    """Return (result, summary) with result "ok", "skip" or "error"; None for an empty scan."""
    text, summary, warning = prepare(raw)
    if show:
        print(repr(text))
    if not text:
        return None  # only line breaks: the scanner sends one when it goes to sleep
    if warning == "not-qrbill":
        print(f"[skip] {summary}: {text[:60]!r}")
        announce("Scan ignored", summary)
        return "skip", summary
    try:
        deliver(text)
    except (subprocess.CalledProcessError, OSError) as e:
        # Say it loudly: otherwise Ctrl+V would paste the previous bill.
        print(f"[error] scan NOT copied, clipboard failed: {e}")
        announce("Scan NOT copied – scan again", f"{summary}\nClipboard error: Ctrl+V would paste something else")
        return "error", summary
    line = f"[ok] copied {len(text.splitlines())} lines: {summary}"
    if warning:
        line += f"  (warning: {warning})"
    print(line)
    announce("QR-bill copied – paste with Ctrl+V", summary + (f"\n⚠ {warning}" if warning else ""))
    return "ok", summary


class Status:
    """The bridge's state as JSON in $XDG_RUNTIME_DIR, for the tray widget,
    which only reads it. Written atomically; a failed write is ignored."""

    def __init__(self, path, mac):
        self.path = path
        self.data = {"pid": os.getpid(), "mac": mac, "scans": 0, "started": time.time()}

    def set(self, **changes):
        self.data.update(changes, updated=time.time())
        tmp = self.path + ".tmp"
        try:
            with open(tmp, "w") as f:
                json.dump(self.data, f)
            os.replace(tmp, self.path)
        except OSError:
            pass


def slept_seconds(base):
    """Seconds the machine was suspended since `base` (an earlier result of _sleep_clock()).
    CLOCK_BOOTTIME keeps counting during suspend, CLOCK_MONOTONIC does not."""
    return _sleep_clock() - base


def _sleep_clock():
    return time.clock_gettime(time.CLOCK_BOOTTIME) - time.monotonic()


def single_instance():
    """The scanner accepts one SPP connection only, so a second copy would
    just see "connection refused". Hold a lock and say so instead."""
    path = os.path.join(RUNTIME_DIR, "qrbill-spp.lock")
    f = open(path, "a+")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        f.seek(0)
        pid = f.read().strip() or "?"
        sys.exit(f"Already running (PID {pid}): that copy is receiving the scans.\n"
                 f"Stop it first (Ctrl+C in its terminal, or: kill {pid}).")
    f.seek(0)
    f.truncate()
    f.write(str(os.getpid()))
    f.flush()
    return f  # keep it open: the lock lasts as long as this process


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--mac", default=os.environ.get("QRBILL_SPP_MAC") or None,
                    help="scanner SPP address (default: $QRBILL_SPP_MAC, else found by --name)")
    ap.add_argument("--name", default=DEFAULT_NAME,
                    help=f"find the paired SPP device whose name starts with this (default {DEFAULT_NAME!r})")
    ap.add_argument("--find", action="store_true", help="print the scanner address that would be used, then exit")
    ap.add_argument("--channel", type=int, help="RFCOMM channel (default: auto-detect)")
    ap.add_argument("--gap", type=float, default=0.4, help="seconds of silence that end a scan (default 0.4)")
    ap.add_argument("--show", action="store_true", help="print each scan with \\r and \\n visible")
    ap.add_argument("--no-clipboard", action="store_true", help="only print, don't touch the clipboard")
    ap.add_argument("--retry-max", type=float, default=15, help="longest wait between connection attempts, seconds (default 15)")
    ap.add_argument("--give-up", type=float, default=5, metavar="MIN",
                    help="stop (exit 0) after MIN minutes without a connected scanner, counted from the start "
                         "or the last disconnect; 0 = never (default 5)")
    args = ap.parse_args()
    sys.stdout.reconfigure(line_buffering=True)  # show log lines at once, also when not on a terminal
    if not args.mac:
        try:
            args.mac = find_scanner(args.name)
        except (LookupError, OSError, ValueError, KeyError, IndexError, subprocess.TimeoutExpired) as e:
            # Exit 2: a setup problem. The unit has RestartPreventExitStatus=2, so it is not retried.
            print(f"[error] {e}", file=sys.stderr)
            if not args.find:
                notify("QR-bill scanner not started", str(e))
            sys.exit(2)
    if args.find:
        print(args.mac)
        return
    lock = single_instance()  # noqa: F841 (held until exit)
    # `systemctl stop` sends SIGTERM: leave through the finally below, so the status says "stopped".
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    status = Status(STATUS_PATH, args.mac)
    try:
        run(args, status)
    except (SystemExit, KeyboardInterrupt):
        if status.data.get("state") != "stopped":
            status.set(state="stopped", reason="stopped", give_up_at=None)
        raise
    except BaseException as e:
        status.set(state="stopped", reason=f"crashed: {e}", give_up_at=None)
        raise


def run(args, status):
    deliver = (lambda t: None) if args.no_clipboard else to_clipboard
    give_up = args.give_up * 60
    channel = args.channel
    waiting_said = False
    delay = 3

    def waiting():
        """Start (or restart) the give-up clock; return its monotonic start."""
        now = time.time()
        status.set(state="waiting", since=now, give_up_at=(now + give_up) if give_up else None)
        return time.monotonic()

    unreachable_since = waiting()
    sleep_base = _sleep_clock()
    while True:
        try:
            if channel:
                sock = connect(args.mac, channel)
            else:
                sock, channel = find_channel(args.mac)
                print(f"[info] RFCOMM channel {channel} (next time: --channel {channel})")
        except OSError as e:
            if not waiting_said:
                print(f"[wait] scanner not connected ({e.strerror or e}); is it in SPP mode and awake? retrying…")
                waiting_said = True
            # After a suspend, stop at the first failed attempt: the monotonic clock paused, and
            # the next morning's first call is exactly when paging must not go on for minutes.
            if give_up and slept_seconds(sleep_base) > 30:
                stop_waiting(f"the laptop slept and the scanner is gone", status)
            left = give_up - (time.monotonic() - unreachable_since)
            if give_up and left <= 0:
                stop_waiting(f"no scanner for {args.give_up:g} min", status)
            # Back off while the scanner is off or in HID mode: every attempt
            # pages the radio, which other Bluetooth devices can feel.
            time.sleep(min(delay, left) if give_up else delay)
            delay = min(delay * 2, args.retry_max)
            continue
        waiting_said = False
        delay = 3
        print(f"[info] connected to {args.mac} – scan a QR-bill (Ctrl+C to quit)")
        status.set(state="connected", since=time.time(), give_up_at=None, channel=channel)
        notify("Scanner connected", "SPP mode – scans go to the clipboard")
        try:
            with sock:
                for raw in read_scans(sock, args.gap, alive=lambda: bluez_connected(args.mac)):
                    r = handle(raw, deliver, notify, args.show)
                    if r:
                        result, summary = r
                        if result == "ok":
                            status.data["scans"] += 1
                        status.set(last_scan={"at": time.time(), "result": result, "summary": summary})
        except OSError as e:
            print(f"[info] connection lost ({e.strerror or e})")
        else:
            print("[info] scanner disconnected (asleep or off), reconnecting when it is back")
        unreachable_since = waiting()
        time.sleep(1)


def stop_waiting(reason, status):
    """Give up: exit 0, so Restart=on-failure does not bring the pager back.
    Say it loudly, or a later scan would go nowhere and Ctrl+V would paste an old bill."""
    print(f"[stop] {reason}: stopping, so the radio is not paged all day. Start it again when needed.")
    notify("QR-bill scanner stopped",
           f"Stopped: {reason}. Scans will NOT reach the clipboard now; "
           "start it again from the tray when you need it.")
    status.set(state="stopped", reason=reason, give_up_at=None)
    sys.exit(0)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
