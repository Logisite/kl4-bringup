#!/usr/bin/env python3
"""
kl4.py - persistent USB console bridge for the KL4 ramboot kernel.

The phone's gadget exposes a CDC-ACM serial port. If we simply open and close
that port per command, the DTR drop hangs up /dev/ttyGS0 on the phone and the
shell dies. So one long-lived process holds the port open and serves commands
over a Unix socket instead.

    kl4.py up                 start the bridge (detached, keeps the port open)
    kl4.py down               stop it
    kl4.py status             device / socket / permissions
    kl4.py sh "cmd"           run one command in the SAME persistent shell
    kl4.py bg "cmd"           start a long job detached, return immediately
    kl4.py job                tail the last bg job's log
    kl4.py tty                interactive console (Ctrl-] to quit)
    kl4.py log                show unmatched console output (kernel messages)
    kl4.py log -f             follow it

Device and socket can be overridden with --dev / --sock or KL4TTY / KL4SOCK.
If opening the device fails with EACCES, start it through the dialout group:
    sg dialout -c 'python3 tools/kl4.py up'
"""

import argparse
import errno
import glob
import json
import os
import select
import signal
import socket
import sys
import termios
import time

DEF_DEV = os.environ.get("KL4TTY", "/dev/ttyACM0")
# All runtime state stays inside pop9-work, never /tmp.
BASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUN = os.path.join(BASE, "run")
os.makedirs(RUN, exist_ok=True)
DEF_SOCK = os.environ.get("KL4SOCK", os.path.join(RUN, "kl4.sock"))
LOG = os.path.join(RUN, "kl4-console.log")
PIDFILE = os.environ.get("KL4PID", os.path.join(RUN, "kl4.pid"))
BAUD = getattr(termios, "B115200", termios.B9600)


# ---------------------------------------------------------------- tty helpers
def open_tty(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0                                           # iflag: no translation
    attrs[1] = 0                                           # oflag
    attrs[2] = termios.CS8 | termios.CREAD | termios.CLOCAL  # ignore DTR drops
    attrs[3] = 0                                           # lflag: no echo
    attrs[4] = BAUD
    attrs[5] = BAUD
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    return fd


def norm(data):
    return data.decode("utf-8", "replace").replace("\r\n", "\n").replace("\r", "\n")


# ------------------------------------------------------------------- bridge
class Request:
    def __init__(self, sock, cmd, seq, timeout):
        self.sock = sock
        self.cmd = cmd
        self.seq = seq
        self.marker = "__KL4_%d__" % seq
        self.buf = b""
        self.started = False
        self.deadline = time.time() + timeout
        self.created = time.time()
        self.payload = None
        self.payload_off = 0
        self.written = False

    def feed(self, data):
        """Return (done, rc, text)."""
        self.buf += data
        if len(self.buf) > 4 * 1024 * 1024:
            self.buf = self.buf[-1024 * 1024:]

        if not self.started:
            i = self.buf.find(self.marker.encode())
            if i < 0:
                return False, None, None
            # skip the marker itself and the rest of that line
            j = self.buf.find(b"\n", i)
            if j < 0:
                return False, None, None
            self.buf = self.buf[j + 1:]
            self.started = True

        end_pat = self.marker.encode() + b"E"
        k = self.buf.rfind(end_pat)
        if k < 0 and len(self.buf) > 200 * 1024:
            self.buf = self.buf[-200 * 1024:]
            k = self.buf.rfind(end_pat)
            if k < 0:
                return False, None, None
        if k < 0:
            return False, None, None

        text = self.buf[:k]
        tail = self.buf[k:]
        rc = None
        nl = tail.find(b"\n")
        head = tail[:nl if nl >= 0 else len(tail)]
        try:
            rc = int(head[len(end_pat):].split(b"\n")[0].strip() or b"0")
        except ValueError:
            rc = None
        return True, rc, norm(text)


class Attach:
    def __init__(self, sock):
        self.sock = sock


class Bridge:
    def __init__(self, dev, sock_path, log=LOG):
        self.dev_hint = dev
        self.dev = None
        self.fd = None
        self.last_rx = 0.0
        self._cpr_tail = b""
        self._last_open_try = 0.0
        self._open_tty()
        self.srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            os.unlink(sock_path)
        except FileNotFoundError:
            pass
        self.srv.bind(sock_path)
        os.chmod(sock_path, 0o666)
        self.srv.listen(8)
        self.sock_path = sock_path
        self.log_path = log
        self.log = open(log, "ab", buffering=0)
        self.clients = {}          # fileno -> socket
        self.pending_in = {}       # fileno -> bytearray (partial JSON lines)
        self.req = None            # Request
        self.attach = None         # Attach
        self.seq = 0
        self.running = True

    # -- plumbing
    def reply(self, sock, obj):
        try:
            sock.sendall((json.dumps(obj) + "\n").encode())
        except OSError:
            pass

    def close_client(self, sock):
        fn = sock.fileno()
        self.clients.pop(fn, None)
        self.pending_in.pop(fn, None)
        if self.attach and self.attach.sock is sock:
            self.attach = None
        try:
            sock.close()
        except OSError:
            pass

    def tty_write(self, data):
        """Write all data; return True only if fully written.

        On EIO (gadget reset renumbered the ACM node) the tty is
        marked lost so the run loop reopens the current node.
        """
        if self.fd is None:
            return False
        try:
            n = os.write(self.fd, data)
            return n == len(data)
        except OSError as e:
            if e.errno == errno.EIO:
                self._tty_lost()
                return False
            if e.errno == errno.EAGAIN:
                return False
            raise

    def _blog(self, msg):
        try:
            if getattr(self, "log", None) is not None:
                self.log.write(("[bridge] %s\n" % msg).encode())
        except OSError:
            pass

    def _open_tty(self):
        """Open the current ACM node, if any.  Gadget resets renumber
        /dev/ttyACM0 <-> /dev/ttyACM1, so never trust a stale path."""
        if self.fd is not None:
            return True
        cands = []
        if self.dev_hint and os.path.exists(self.dev_hint):
            cands.append(self.dev_hint)
        found = [p_ for p_ in glob.glob("/dev/ttyACM*") if p_ not in cands]
        def _mt(p_):
            try:
                return os.stat(p_).st_mtime
            except OSError:
                return 0
        found.sort(key=_mt, reverse=True)
        cands += found
        for path in cands:
            try:
                self.fd = open_tty(path)
            except OSError:
                continue
            self.dev = path
            self._cpr_tail = b""
            self._blog("tty open %s" % path)
            return True
        return False

    def _close_tty(self):
        if self.fd is not None:
            try:
                os.close(self.fd)
            except OSError:
                pass
        self.fd = None

    def _tty_lost(self):
        self._blog("tty lost (%s); will reopen" % (self.dev or self.dev_hint))
        self._close_tty()
        if self.req is not None:
            req = self.req
            self.req = None
            self.reply(req.sock, {"rc": 125, "out": "",
                                   "error": "tty lost (gadget reset); retry command"})

    def _cpr_scan(self, data):
        """Reply to cursor-position queries (ESC[6n) from the phone
        shell editor; unanswered, they eat the next command bytes."""
        buf = self._cpr_tail + data
        if b"\x1b[6n" in buf:
            self.tty_write(b"\x1b[1;1R")
        self._cpr_tail = buf[-3:]

    def _maybe_write_pending(self):
        """Write a deferred request payload once the tty is quiet,
        so bytes are not consumed as a cursor-position reply."""
        req = self.req
        if req is None or req.written or req.payload is None or self.fd is None:
            return
        now = time.time()
        if now - self.last_rx < 0.3 and now - req.created < 2.0:
            return
        try:
            n = os.write(self.fd, req.payload[req.payload_off:])
        except OSError as e:
            if e.errno == errno.EIO:
                self._tty_lost()
            return
        req.payload_off += n
        if req.payload_off >= len(req.payload):
            req.written = True

    # -- main loop
    def run(self):
        signal.signal(signal.SIGTERM, lambda *a: setattr(self, "running", False))
        signal.signal(signal.SIGINT, lambda *a: setattr(self, "running", False))
        try:
            with open(PIDFILE, "w") as f:
                f.write("%d\n" % os.getpid())
        except OSError:
            pass
        while self.running:
            if self.fd is None and time.time() - self._last_open_try >= 0.5:
                self._last_open_try = time.time()
                self._open_tty()
            self._maybe_write_pending()
            rlist = ([self.fd] if self.fd is not None else []) + [self.srv] + list(self.clients.values())
            try:
                r, _, _ = select.select(rlist, [], [], 0.2)
            except InterruptedError:
                continue

            for s in r:
                if s is self.srv:
                    try:
                        c, _ = self.srv.accept()
                        c.setblocking(False)
                        self.clients[c.fileno()] = c
                        self.pending_in[c.fileno()] = bytearray()
                    except OSError:
                        pass
                elif s is self.fd:
                    self.on_tty()
                else:
                    self.on_client(s)

            self.check_timeout()

        self.shutdown()

    def on_tty(self):
        if self.fd is None:
            return
        try:
            data = os.read(self.fd, 8192)
        except OSError as e:
            if e.errno == errno.EIO:
                self._tty_lost()
                return
            if e.errno == errno.EAGAIN:
                return
            raise
        if not data:
            if self.dev and not os.path.exists(self.dev):
                self._tty_lost()
            return
        self.last_rx = time.time()
        self._cpr_scan(data)

        if self.attach:
            try:
                self.attach.sock.sendall(data)
                return
            except OSError:
                self.attach = None

        if self.req:
            done, rc, text = self.req.feed(data)
            if done:
                self.reply(self.req.sock, {"rc": rc, "out": text})
                self.req = None
            return

        # nobody waiting: keep it for `log`
        try:
            self.log.write(data)
        except OSError:
            pass

    def on_client(self, sock):
        try:
            data = sock.recv(4096)
        except BlockingIOError:
            return
        except OSError:
            self.close_client(sock)
            return
        if not data:
            self.close_client(sock)
            return

        if self.attach and self.attach.sock is sock:
            self.tty_write(data)
            return

        buf = self.pending_in.setdefault(sock.fileno(), bytearray())
        buf += data
        while b"\n" in buf:
            line, _, rest = bytes(buf).partition(b"\n")
            buf[:] = rest
            if not line.strip():
                continue
            try:
                msg = json.loads(line)
            except json.JSONDecodeError:
                self.reply(sock, {"rc": 2, "out": "", "error": "bad json"})
                continue
            self.handle_msg(sock, msg)

    def handle_msg(self, sock, msg):
        cmd = msg.get("cmd", "")
        if cmd == "__quit__":
            self.running = False
            return
        if cmd == "__status__":
            self.reply(sock, {"rc": 0, "out": json.dumps({
                "dev": self.dev or self.dev_hint, "tty_open": self.fd is not None, "busy": bool(self.req),
                "attached": bool(self.attach), "clients": len(self.clients)})})
            return
        if cmd == "__attach__":
            if self.req:
                self.reply(sock, {"rc": 1, "out": "", "error": "busy"})
                return
            self.attach = Attach(sock)
            self.reply(sock, {"rc": 0, "out": "attached"})
            return

        if self.req:
            self.reply(sock, {"rc": 1, "out": "", "error": "busy"})
            return
        self.seq += 1
        timeout = float(msg.get("timeout", 60.0))
        req = Request(sock, cmd, self.seq, timeout)
        self.req = req
        # The marker is assembled from two pieces on the shell side, so the
        # full marker string never appears in the echoed command line; it only
        # shows up when $KL4M is expanded.
        payload = (
            "KL4A=__KL4_; KL4B=%d__; KL4M=${KL4A}${KL4B}; echo $KL4M; { %s\n}; echo ${KL4M}E$?\n"
            % (req.seq, cmd)
        )
        # Deferred: the run loop writes once the tty is quiescent
        # (see _maybe_write_pending).
        req.payload = payload.encode()
        req.payload_off = 0
        req.written = False

    def check_timeout(self):
        if self.req and time.time() > self.req.deadline:
            req = self.req
            self.req = None
            self.tty_write(b"\x03")          # interrupt whatever is stuck
            try:
                self.reply(req.sock, {"rc": 124, "out": "", "error": "timeout"})
            except OSError:
                pass

    def shutdown(self):
        if self.req:
            self.reply(self.req.sock, {"rc": 1, "out": "", "error": "shutting down"})
        for s in list(self.clients.values()):
            self.close_client(s)
        self._close_tty()
        try:
            self.srv.close()
        except OSError:
            pass
        try:
            os.unlink(self.sock_path)
        except OSError:
            pass
        try:
            if open(PIDFILE).read().strip() == str(os.getpid()):
                os.unlink(PIDFILE)
        except OSError:
            pass
        self.log.close()


# ------------------------------------------------------------------- client
def connect(sock_path, wait=0.0):
    end = time.time() + wait
    while True:
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(sock_path)
            return s
        except (FileNotFoundError, ConnectionRefusedError):
            if time.time() >= end:
                return None
            time.sleep(0.2)
        except OSError:
            return None


def request(sock_path, msg, timeout=None):
    s = connect(sock_path, wait=0.0)
    if s is None:
        return None
    if timeout:
        msg["timeout"] = timeout
    s.sendall((json.dumps(msg) + "\n").encode())
    s.settimeout((timeout or 60.0) + 10)
    buf = b""
    while b"\n" not in buf:
        try:
            chunk = s.recv(65536)
        except socket.timeout:
            break
        if not chunk:
            break
        buf += chunk
    s.close()
    try:
        return json.loads(buf.split(b"\n", 1)[0])
    except (json.JSONDecodeError, IndexError):
        return None


def cmd_up(args):
    if connect(args.sock, 0):
        print("bridge already running on %s" % args.sock)
        return 0
    try:
        _fd = open_tty(args.dev)
        os.close(_fd)
    except PermissionError:
        print("kl4: permission denied on %s" % args.dev, file=sys.stderr)
        print("  start it through the group that owns the device:", file=sys.stderr)
        print("  sg dialout -c \"python3 %s up\"" % os.path.abspath(__file__), file=sys.stderr)
        return 2
    except FileNotFoundError:
        print("kl4: %s not present (is the phone's gadget enumerated?)" % args.dev,
              file=sys.stderr)
        return 2

    if not args.foreground:
        pid = os.fork()
        if pid:
            # wait for the socket to appear, then report readiness
            if connect(args.sock, 5.0):
                print("bridge up: %s -> %s" % (args.dev, args.sock))
                return 0
            print("kl4: bridge did not come up", file=sys.stderr)
            return 1
        os.setsid()
        # keep background bridge independent of the launching shell
        devnull = os.open(os.devnull, os.O_RDWR)
        os.dup2(devnull, 0)
        os.dup2(devnull, 1)
    else:
        print("bridge up (foreground): %s -> %s" % (args.dev, args.sock))

    bridge = Bridge(args.dev, args.sock)
    try:
        bridge.run()
    except Exception as e:                      # noqa: BLE001 - report and exit
        print("kl4 bridge error: %s" % e, file=sys.stderr)
        return 1
    return 0


def cmd_down(args):
    # Refuse to drop the bridge while a command is in flight: the phone's
    # shell is then blocked waiting for that child, and losing the tty leaves
    # it wedged until a power cycle.
    r = request(args.sock, {"cmd": "__status__"})
    if r is not None:
        try:
            st = json.loads(r.get("out") or "{}")
        except json.JSONDecodeError:
            st = {}
        if st.get("busy") and not getattr(args, "force", False):
            print("kl4: a command is still running - not stopping the bridge.", file=sys.stderr)
            print("     Wait for it (kl4.py status) or pass --force if you accept", file=sys.stderr)
            print("     that the phone shell may need a power cycle.", file=sys.stderr)
            return 1
        if request(args.sock, {"cmd": "__quit__"}) is not None:
            print("bridge stopped")
            return 0
    # Socket gone but the process may still be alive: use the pidfile.
    try:
        pid = int(open(PIDFILE).read().strip())
        os.kill(pid, signal.SIGTERM)
        print("bridge stopped (pid %d)" % pid)
        return 0
    except (OSError, ValueError):
        pass
    print("no bridge on %s" % args.sock)
    return 1


def cmd_bg(args):
    """Start a long job detached on the phone and return at once.

    The interactive shell must never sit in wait() for a minutes-long child:
    if the tty is then lost, the shell cannot get back to its prompt.
    """
    q = args.command.replace("'", "'\\''")
    wrap = ("setsid sh -c '%s' </dev/null >/tmp/kl4-job.log 2>&1 & "
            "echo KL4BG_PID=$!") % q
    r = request(args.sock, {"cmd": wrap}, timeout=args.timeout)
    if r is None:
        print("kl4: no bridge on %s (run: kl4.py up)" % args.sock, file=sys.stderr)
        return 2
    out = (r.get("out") or "").strip()
    print(out or "job started")
    return 0


def cmd_job(args):
    args.command = ("echo '=== job log (tail) ==='; "
                    "tail -n %d /tmp/kl4-job.log 2>/dev/null || echo 'no job log'"
                    % args.lines)
    return cmd_sh(args)


def cmd_status(args):
    present = os.path.exists(args.dev)
    sock_ok = os.path.exists(args.sock)
    print("device : %s %s" % (args.dev, "present" if present else "MISSING"))
    print("socket : %s %s" % (args.sock, "present" if sock_ok else "MISSING"))
    if present:
        try:
            st = os.stat(args.dev)
            print("perms  : %o  uid=%d gid=%d" % (st.st_mode & 0o777, st.st_uid, st.st_gid))
        except OSError:
            pass
    if sock_ok:
        r = request(args.sock, {"cmd": "__status__"})
        print("bridge : %s" % (r and r.get("out")))
    return 0


def cmd_sh(args):
    r = request(args.sock, {"cmd": args.command}, timeout=args.timeout)
    if r is None:
        print("kl4: no bridge on %s (run: kl4.py up)" % args.sock, file=sys.stderr)
        return 2
    if r.get("out"):
        sys.stdout.write(r["out"])
        if not r["out"].endswith("\n"):
            sys.stdout.write("\n")
    if r.get("error") and r.get("error") != "timeout":
        print("kl4: %s" % r["error"], file=sys.stderr)
    return 0 if r.get("rc") in (0, None) else r.get("rc")


def cmd_tty(args):
    s = connect(args.sock, wait=3.0)
    if s is None:
        print("kl4: no bridge on %s (run: kl4.py up)" % args.sock, file=sys.stderr)
        return 2
    s.sendall(b'{"cmd":"__attach__"}\n')
    s.settimeout(None)
    # consume the ack line
    ack = b""
    while b"\n" not in ack:
        ack += s.recv(1)

    print("[kl4] attached; Ctrl-] to detach", file=sys.stderr)
    old = termios.tcgetattr(sys.stdin)
    try:
        import tty as ttymod
        ttymod.setraw(sys.stdin.fileno())
        while True:
            r, _, _ = select.select([s, sys.stdin], [], [], 0.2)
            if s in r:
                try:
                    data = s.recv(65536)
                except OSError:
                    data = b""
                if not data:
                    break
                os.write(sys.stdout.fileno(), data)
            if sys.stdin in r:
                data = os.read(sys.stdin.fileno(), 4096)
                if data == b"\x1d":
                    break
                s.sendall(data)
    finally:
        termios.tcsetattr(sys.stdin, termios.TCSADRAIN, old)
        s.close()
    print("\n[kl4] detached", file=sys.stderr)
    return 0


def cmd_log(args):
    path = args.logfile
    if not os.path.exists(path):
        print("no log at %s yet" % path)
        return 0
    with open(path, "rb") as f:
        if args.follow:
            f.seek(0, os.SEEK_END)
            try:
                while True:
                    chunk = f.read(65536)
                    if chunk:
                        sys.stdout.write(norm(chunk))
                        sys.stdout.flush()
                    else:
                        time.sleep(0.3)
            except KeyboardInterrupt:
                return 0
        data = f.read()
    sys.stdout.write(norm(data[-args.tail:]))
    return 0


def main():
    ap = argparse.ArgumentParser(description="KL4 USB console bridge")
    ap.add_argument("--dev", default=DEF_DEV)
    ap.add_argument("--sock", default=DEF_SOCK)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("up", help="start the bridge")
    p.add_argument("--foreground", action="store_true")
    p.set_defaults(fn=cmd_up)

    p = sub.add_parser("down", help="stop the bridge")
    p.add_argument("--force", action="store_true",
                   help="stop even if a command is still running (may wedge the phone shell)")
    p.set_defaults(fn=cmd_down)

    p = sub.add_parser("status", help="show device/socket state")
    p.set_defaults(fn=cmd_status)

    p = sub.add_parser("sh", help="run a command in the persistent shell")
    p.add_argument("command")
    p.add_argument("--timeout", type=float, default=60.0)
    p.set_defaults(fn=cmd_sh)

    p = sub.add_parser("bg", help="start a long command detached on the phone")
    p.add_argument("command")
    p.add_argument("--timeout", type=float, default=20.0)
    p.set_defaults(fn=cmd_bg)

    p = sub.add_parser("job", help="show the tail of the last bg job's log")
    p.add_argument("--lines", type=int, default=30)
    p.add_argument("--timeout", type=float, default=30.0)
    p.set_defaults(fn=cmd_job)

    p = sub.add_parser("tty", help="interactive console")
    p.set_defaults(fn=cmd_tty)

    p = sub.add_parser("log", help="show console output nobody consumed")
    p.add_argument("--follow", "-f", action="store_true")
    p.add_argument("--tail", type=int, default=65536)
    p.add_argument("--logfile", default=LOG)
    p.set_defaults(fn=cmd_log)

    args = ap.parse_args()
    return args.fn(args)


if __name__ == "__main__":
    sys.exit(main())
