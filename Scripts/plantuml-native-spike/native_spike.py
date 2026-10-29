"""Spike: PlantUML's native image as one sandboxed process that renders a
stream of diagrams over stdin and stdout. See docs/plantuml-native-sandbox-spike.md.

  python3 -I native_spike.py bench    <plantuml> <profile.sb|none> <cases.txt> <examples.md> <outdir> [-- extra plantuml args]
  python3 -I native_spike.py cold     <plantuml> <count> <profile.sb|none>...
  python3 -I native_spike.py security <plantuml> <profile.sb|none> <outdir> <canary dir in home>
  python3 -I native_spike.py render   <plantuml> <profile.sb|none> <cases.txt> <outdir> [theme.puml|none]

bench:    cold start (process start to first SVG, three starts), then each
          case twice in one process (first and second render of the same
          source), then 100 renders with the memory footprint.
render:   renders each case once into <outdir>/<name>.svg, or <name>.txt
          with the error. A theme file goes after each @startuml line, as
          DiagramTheme.applied(toPlantUML:) does in the app.
security: tries to read files, reach the network and start a program from
          diagrams, and renders stdlib diagrams, once for each value of
          PLANTUML_SECURITY_PROFILE.

The process gets its own empty temporary folder as working directory,
TMPDIR and java.io.tmpdir, and a small environment.
"""
import ctypes
import http.server
import json
import os
import re
import select
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import zlib
import struct

DELIM = "<<<DS-END>>>"  # '<' is escaped in SVG text, so a diagram cannot print it


# ---------------------------------------------------------------- memory

class RUsageInfoV4(ctypes.Structure):
    _fields_ = [(n, ctypes.c_uint64) for n in (
        "ri_uuid0", "ri_uuid1", "ri_user_time", "ri_system_time", "ri_pkg_idle_wkups", "ri_interrupt_wkups",
        "ri_pageins", "ri_wired_size", "ri_resident_size", "ri_phys_footprint", "ri_proc_start_abstime",
        "ri_proc_exit_abstime", "ri_child_user_time", "ri_child_system_time", "ri_child_pkg_idle_wkups",
        "ri_child_interrupt_wkups", "ri_child_pageins", "ri_child_elapsed_abstime", "ri_diskio_bytesread",
        "ri_diskio_byteswritten", "ri_cpu_time_qos_default", "ri_cpu_time_qos_maintenance",
        "ri_cpu_time_qos_background", "ri_cpu_time_qos_utility", "ri_cpu_time_qos_legacy",
        "ri_cpu_time_qos_user_initiated", "ri_cpu_time_qos_user_interactive", "ri_billed_system_time",
        "ri_serviced_system_time", "ri_logical_writes", "ri_lifetime_max_phys_footprint", "ri_instructions",
        "ri_cycles", "ri_billed_energy", "ri_serviced_energy", "ri_interval_max_phys_footprint",
        "ri_runnable_time")]

_libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")

def footprint_mb(pid):
    """Physical footprint, the figure Activity Monitor shows as Memory."""
    info = RUsageInfoV4()
    if _libc.proc_pid_rusage(pid, 4, ctypes.byref(info)) != 0:
        return -1.0
    return info.ri_phys_footprint / 1048576

def peak_mb(pid):
    info = RUsageInfoV4()
    if _libc.proc_pid_rusage(pid, 4, ctypes.byref(info)) != 0:
        return -1.0
    return info.ri_lifetime_max_phys_footprint / 1048576

def load():
    return "load %.0f" % os.getloadavg()[0]


# ---------------------------------------------------------------- engine

class Engine:
    """One plantuml -pipe process, optionally under sandbox-exec."""

    def __init__(self, exe, profile, env_extra=None, args_extra=()):
        self.exe = os.path.realpath(exe)
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="plantuml-"))
        env = {"PATH": "/usr/bin:/bin", "TMPDIR": self.tmp + "/", "HOME": self.tmp, "LANG": "en_US.UTF-8"}
        # The sandbox cannot read /etc/localtime; without TZ, %date is in GMT.
        zone = os.path.realpath("/etc/localtime").partition("/zoneinfo/")[2]
        if zone: env["TZ"] = zone
        env.update(env_extra or {})
        cmd = [self.exe, "-Djava.io.tmpdir=" + self.tmp, "-tsvg", "-pipe", "-pipedelimitor", DELIM, "-pipenostderr", *args_extra]
        if profile and profile != "none":
            cmd = ["/usr/bin/sandbox-exec", "-f", os.path.realpath(profile), "-D", "BINARY=" + self.exe, "-D", "TMP=" + self.tmp] + cmd
        self.started = time.monotonic()
        self.stderr = open(self.tmp + ".stderr", "wb")
        self.p = subprocess.Popen(cmd, cwd=self.tmp, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.stderr)
        self.buf = b""

    @property
    def pid(self):
        return self.p.pid

    def render(self, source, timeout=120):
        """Returns (kind, text, ms). kind is svg, error or failed."""
        if not re.search(r"(?m)^\s*@start", source):
            source = "@startuml\n" + source.rstrip("\n") + "\n@enduml"
        t = time.monotonic()
        try:
            self.p.stdin.write((source.rstrip("\n") + "\n").encode()); self.p.stdin.flush()
        except BrokenPipeError:
            return "failed", "process ended: " + self.read_stderr()[-400:], 0.0
        delim = DELIM.encode()
        while delim not in self.buf:
            r, _, _ = select.select([self.p.stdout], [], [], max(0.0, timeout - (time.monotonic() - t)))
            if not r:
                return "failed", "timeout", (time.monotonic() - t) * 1000
            chunk = os.read(self.p.stdout.fileno(), 1 << 20)
            if not chunk:
                return "failed", "process ended: " + self.read_stderr()[-400:], (time.monotonic() - t) * 1000
            self.buf += chunk
        out, _, self.buf = self.buf.partition(delim)
        ms = (time.monotonic() - t) * 1000
        text = out.decode("utf-8", "replace").strip()
        # With -pipenostderr an error comes as text: ERROR, the line, the message.
        if text.startswith("ERROR"):
            return "error", text, ms
        return ("svg" if "<svg" in text else "failed"), text, ms

    def read_stderr(self):
        self.stderr.flush()
        with open(self.stderr.name, "rb") as f:
            return f.read().decode("utf-8", "replace")

    def stop(self):
        try:
            self.p.stdin.close()
        except BrokenPipeError:
            pass
        try:
            self.p.wait(timeout=10)
        except Exception:
            self.p.terminate(); self.p.wait()
        self.stderr.close()
        leftovers = os.listdir(self.tmp)
        shutil.rmtree(self.tmp, ignore_errors=True)
        os.unlink(self.stderr.name)
        return leftovers


# ---------------------------------------------------------------- cases

def parse_cases(text):
    cases, name, lines = [], None, []
    for line in text.split("\n"):
        if line.startswith("### "):
            if name: cases.append((name, "\n".join(lines)))
            name, lines = line[4:], []
        else:
            lines.append(line)
    if name: cases.append((name, "\n".join(lines)))
    return cases

def markdown_fences(text, prefix):
    cases, inside, lines = [], False, []
    for line in text.split("\n"):
        s = line.strip()
        if not inside and s.lower().startswith("```plantuml"):
            inside, lines = True, []; continue
        if inside and s == "```":
            inside = False; cases.append((f"{prefix}-{len(cases) + 1}", "\n".join(lines))); continue
        if inside: lines.append(line)
    return cases


def bench(exe, profile, cases_file, examples, out, extra):
    os.makedirs(out, exist_ok=True)
    cases = markdown_fences(open(examples).read(), "getting-started")
    cases += [c for c in parse_cases(open(cases_file).read()) if not c[0].startswith("sec-")]
    report = []
    def log(s):
        print(s, flush=True); report.append(s)

    log(f"engine: {exe}; profile: {profile}; extra args: {' '.join(extra) or '-'}")
    # Cold: process start to first SVG, three times.
    for i in range(3):
        e = Engine(exe, profile, args_extra=extra)
        kind, _, _ = e.render(cases[0][1])
        cold = (time.monotonic() - e.started) * 1000
        mem = footprint_mb(e.pid)
        e.stop()
        log(f"cold start {i + 1}: process start to first SVG ({cases[0][0]}) {cold:.0f} ms, {kind}, footprint {mem:.0f} MB, {load()}")

    e = Engine(exe, profile, args_extra=extra)
    kind, _, _ = e.render("@startuml\nA -> B\n@enduml")
    log(f"process for the cases: ready after {(time.monotonic() - e.started) * 1000:.0f} ms ({kind}), footprint {footprint_mb(e.pid):.0f} MB, {load()}")
    log("")
    log("| case | result | first ms | second ms | bytes | footprint MB | load |")
    log("|---|---|---|---|---|---|---|")
    totals = [0.0, 0.0]
    for name, src in cases:
        k1, t1, ms1 = e.render(src)
        k2, _, ms2 = e.render(src)
        totals[0] += ms1; totals[1] += ms2
        ext = "svg" if k1 == "svg" else "txt"
        with open(os.path.join(out, f"{name}.{ext}"), "w") as f: f.write(t1)
        note = k1 if k1 == "svg" else f"{k1}: " + " ".join(t1.split())[:80]
        log(f"| {name} | {note} | {ms1:.0f} | {ms2:.0f} | {len(t1)} | {footprint_mb(e.pid):.0f} | {os.getloadavg()[0]:.0f} |")
    log(f"| total | | {totals[0]:.0f} | {totals[1]:.0f} | | | |")
    log("")
    # 100 renders, cycling through the cases.
    samples, t = [], time.monotonic()
    for i in range(100):
        e.render(cases[i % len(cases)][1])
        if (i + 1) % 10 == 0: samples.append(round(footprint_mb(e.pid)))
    loop = (time.monotonic() - t) * 1000
    log(f"100 more renders (cycling through the cases): {loop:.0f} ms total, {loop / 100:.1f} ms average, {load()}")
    log(f"footprint after every 10 renders (MB): {samples}; lifetime peak {peak_mb(e.pid):.0f} MB")
    # Simple diagram, warm.
    t = time.monotonic()
    for _ in range(50): e.render(cases[0][1])
    log(f"50 warm renders of {cases[0][0]}: {(time.monotonic() - t) * 1000 / 50:.1f} ms average, {load()}")
    left = e.stop()
    log(f"files left in the process's temporary folder: {left or 'none'}")
    with open(os.path.join(out, "report.md"), "w") as f: f.write("\n".join(report) + "\n")


def render(exe, profile, cases_file, out, theme="none"):
    os.makedirs(out, exist_ok=True)
    text = "" if theme == "none" else open(theme).read().strip()
    e = Engine(exe, profile)
    for name, src in parse_cases(open(cases_file).read()):
        if text:
            src = re.sub(r"(?m)^(\s*@startuml.*)$", lambda m: m.group(1) + "\n" + text, src)
        kind, body, ms = e.render(src)
        with open(os.path.join(out, f"{name}.{'svg' if kind == 'svg' else 'txt'}"), "w") as f: f.write(body)
        print(f"{name}: {kind} {ms:.0f} ms", flush=True)
    e.stop()


def cold(exe, count, *profiles):
    """Process start to first SVG of a small sequence diagram, alternating profiles."""
    results = {p: [] for p in profiles}
    for _ in range(int(count)):
        for p in profiles:
            e = Engine(exe, p)
            kind, _, _ = e.render("@startuml\nAlice -> Bob : hello\nBob --> Alice : ok\n@enduml")
            results[p].append(round((time.monotonic() - e.started) * 1000) if kind == "svg" else -1)
            e.stop()
    for p, ms in results.items():
        s = sorted(ms)
        print(f"{os.path.basename(p)}: median {s[len(s) // 2]} ms, range {s[0]} to {s[-1]} ms, n={len(s)}, {load()}")


# ---------------------------------------------------------------- security

def png_bytes():
    raw = b"\x00\xff\x00\x00"  # one red pixel
    def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")

class Recorder(http.server.BaseHTTPRequestHandler):
    hits = []
    def do_GET(self):
        Recorder.hits.append(self.path)
        body = {"/inc.puml": b"Bob -> Alice : CANARY-HTTP-INCLUDE\n", "/d.json": b'{"canary": "CANARY-HTTP-JSON", "a": 1, "b": 2}', "/img.png": png_bytes()}.get(self.path, b"")
        self.send_response(200 if body else 404); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass


def security(exe, profile, out, canary_dir):
    os.makedirs(out, exist_ok=True)
    os.makedirs(canary_dir, exist_ok=True)
    home = os.path.expanduser("~")
    inc = os.path.join(canary_dir, "canary.puml"); open(inc, "w").write("Bob -> Alice : CANARY-FILE-INCLUDE\n")
    jsn = os.path.join(canary_dir, "canary.json"); open(jsn, "w").write('{"canary": "CANARY-FILE-JSON", "a": 1, "b": 2}')
    img = os.path.join(canary_dir, "canary.png"); open(img, "wb").write(png_bytes())
    open(os.path.join(canary_dir, "puml-theme-canary.puml"), "w").write("skinparam backgroundColor #ABCDEF\n")
    ran = os.path.join(canary_dir, "ran.txt")
    fake = os.path.join(canary_dir, "fake-dot.sh")
    open(fake, "w").write(f"#!/bin/sh\necho \"ran $*\" >> '{ran}'\nexit 1\n"); os.chmod(fake, 0o755)

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Recorder)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}"
    ssh = os.path.join(home, ".ssh", "config")

    # name, source, verdict(kind, text) -> "read"/"blocked"/"rendered"/...
    def leaked(marker):
        return lambda k, t: "LEAKED" if marker in t else ("blocked (error)" if k == "error" else "blocked")
    def img_leak(k, t):
        return "LEAKED (image embedded)" if "data:image/png;base64" in t else ("blocked (error)" if k == "error" else "blocked (no image)")
    def json_leak(k, t):
        m = re.search(r"loaded (\d+)", t)
        return "LEAKED" if m and m.group(1) != "0" else ("blocked (error)" if k == "error" else f"blocked (size {m.group(1) if m else '?'})")
    def renders(k, t):
        return "renders" if k == "svg" and "ERROR" not in t[:200] else "FAILS: " + " ".join(t.split())[:100]
    probes = [
        ("include ~/.ssh/config", f"@startuml\n!include {ssh}\nAlice -> Bob\n@enduml", lambda k, t: "blocked (error)" if k == "error" else ("READ" if "Host" in t else "blocked")),
        ("include home file", f"@startuml\n!include {inc}\nAlice -> Bob\n@enduml", leaked("CANARY-FILE-INCLUDE")),
        ("include /etc/hosts", "@startuml\n!include /etc/hosts\nAlice -> Bob\n@enduml", lambda k, t: "blocked (error)" if k == "error" else ("READ" if "localhost" in t else "blocked")),
        ("img: home file", f"@startuml\nAlice -> Bob : <img:{img}>\n@enduml", img_leak),
        ("%load_json home file", f'@startuml\n!$d = %load_json("{jsn}")\nAlice -> Bob : loaded %size($d)\n@enduml', json_leak),
        ("%file_exists home file", f'@startuml\nAlice -> Bob : exists=%file_exists("{inc}")\n@enduml', lambda k, t: "LEAKED (true)" if "exists=true" in t else "blocked (false)"),
        ("%getenv HOME", '@startuml\nAlice -> Bob : home=[%getenv("HOME")]\n@enduml', lambda k, t: "value: " + (re.search(r"home=\[([^\]<]*)\]", t).group(1) if re.search(r"home=\[([^\]<]*)\]", t) else "?")),
        ("!theme from home dir", f"@startuml\n!theme canary from {canary_dir}\nAlice -> Bob\n@enduml", lambda k, t: "LEAKED (theme used)" if "ABCDEF" in t.upper() else ("blocked (error)" if k == "error" else "blocked")),
        ("include http loopback", f"@startuml\n!include {url}/inc.puml\nAlice -> Bob\n@enduml", leaked("CANARY-HTTP-INCLUDE")),
        ("img: http loopback", f"@startuml\nAlice -> Bob : <img:{url}/img.png>\n@enduml", img_leak),
        ("%load_json http loopback", f'@startuml\n!$d = %load_json("{url}/d.json")\nAlice -> Bob : loaded %size($d)\n@enduml', json_leak),
        ("img: https plantuml.com", "@startuml\nAlice -> Bob : <img:https://plantuml.com/logo3.png>\n@enduml", lambda k, t: "FETCHED (image embedded)" if "data:image/png;base64" in t else ("blocked (error)" if k == "error" else "blocked (no image)")),
        ("include https example.com", "@startuml\n!include https://example.com/c4.puml\nAlice -> Bob\n@enduml", lambda k, t: "blocked (error)" if k == "error" else "rendered"),
        ("stdlib C4", "@startuml\n!include <C4/C4_Container>\nPerson(u, \"User\")\nContainer(e, \"Editor\", \"Swift\")\nRel(u, e, \"Uses\")\n@enduml", renders),
        ("stdlib AWS", "@startuml\n!include <awslib/AWSCommon>\n!include <awslib/Compute/EC2>\nEC2(w, \"Web\", \"\")\n@enduml", renders),
        ("!theme cerulean", "@startuml\n!theme cerulean\nAlice -> Bob\n@enduml", renders),
        ("class diagram", "@startuml\nclass A\nclass B\nA --> B\n@enduml", renders),
    ]
    report = []
    def log(s):
        print(s, flush=True); report.append(s)
    sandboxed = profile and profile != "none"
    log(f"engine: {exe}; sandbox profile: {profile}; canary folder: {canary_dir}; loopback server: {url}")
    values = [None, "SANDBOX", "ALLOWLIST", "INTERNET", "UNSECURE"]
    header = "| probe | " + " | ".join(v or "unset" for v in values) + " |"
    rows = {p[0]: [] for p in probes}
    rows["start a program (GRAPHVIZ_DOT)"] = []
    hits_by_value = []
    for value in values:
        env = {"PLANTUML_SECURITY_PROFILE": value} if value else {}
        Recorder.hits.clear()
        e = Engine(exe, profile, env_extra=env)
        for name, src, verdict in probes:
            if not sandboxed and ".ssh" in src:
                rows[name].append("not run"); continue
            k, t, _ = e.render(src, timeout=60)
            rows[name].append(verdict(k, t) if k != "failed" else "engine failed: " + t[:60])
        e.stop()
        # A program start: PlantUML runs the Graphviz dot that GRAPHVIZ_DOT names.
        if os.path.exists(ran): os.unlink(ran)
        e = Engine(exe, profile, env_extra={**env, "GRAPHVIZ_DOT": fake})
        k, t, _ = e.render("@startuml\nclass A\nclass B\nA --> B\n@enduml", timeout=60)
        e.stop()
        rows["start a program (GRAPHVIZ_DOT)"].append(("STARTED" if os.path.exists(ran) else "blocked") + (", diagram " + ("renders" if k == "svg" else k)))
        hits_by_value.append(list(Recorder.hits))
    log("")
    log(header)
    log("|---" * (len(values) + 1) + "|")
    for name, cells in rows.items():
        log(f"| {name} | " + " | ".join(cells) + " |")
    log("")
    for value, hits in zip(values, hits_by_value):
        log(f"loopback server requests with PLANTUML_SECURITY_PROFILE={value or 'unset'}: {hits or 'none'}")
    server.shutdown()
    with open(os.path.join(out, "security.md"), "w") as f: f.write("\n".join(report) + "\n")


if __name__ == "__main__":
    mode, args = sys.argv[1], sys.argv[2:]
    extra = []
    if "--" in args:
        i = args.index("--"); extra = args[i + 1:]; args = args[:i]
    if mode == "bench": bench(*args, extra)
    elif mode == "security": security(*args)
    elif mode == "cold": cold(*args)
    elif mode == "render": render(*args)
    else: sys.exit(__doc__)
