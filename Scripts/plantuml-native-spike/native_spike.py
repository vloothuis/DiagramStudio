"""Spike: PlantUML's native image as one sandboxed process that renders a
stream of diagrams over stdin and stdout. See docs/plantuml-native-sandbox-spike.md.

  python3 -I native_spike.py bench    <plantuml> <profile.sb|none> <cases.txt> <examples.md> <outdir> [-- extra plantuml args]
  python3 -I native_spike.py cold     <plantuml> <count> <profile.sb|none>...
  python3 -I native_spike.py security <plantuml> <profile.sb|none> <outdir> <canary dir in home>
  python3 -I native_spike.py render   <plantuml> <profile.sb|none> <cases.txt> <outdir> [theme.puml|none]
  python3 -I native_spike.py profile  <profile.sb> <dot> <outdir> <canary dir in home>
  python3 -I native_spike.py render-each <program> <cases.txt> <outdir> [theme.puml|none]

Add --dot <path> to bench, cold, security and render to give the sandboxed
process the bundled Graphviz dot (the profile's DOT and GRAPHVIZ_DOT).
Without it, PlantUML uses Smetana.

bench:    cold start (process start to first SVG, three starts), then each
          case twice in one process (first and second render of the same
          source), then 100 renders with the memory footprint.
render:   renders each case once into <outdir>/<name>.svg, or <name>.txt
          with the error. A theme file goes after each @startuml line, as
          DiagramTheme.applied(toPlantUML:) does in the app.
render-each: as render, for another engine (plantuml.rs). It starts the
          program once per case, writes the source to its standard input
          and reads the SVG from standard output. A failure, a crash or a
          timeout gives <name>.txt with the reason. The program gets an
          empty folder, PATH=/usr/bin:/bin and PLANTUML_NO_DOT=1, so
          plantuml.rs uses its own layout and not a Graphviz dot.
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
import socket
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

# The Graphviz dot for the sandboxed process: --dot <path> on the command
# line. The profile's DOT parameter and GRAPHVIZ_DOT name it. Without it,
# DOT names a file that does not exist, and PlantUML falls back to Smetana.
DOT = None
NO_DOT = "/var/empty/no-dot"


class Engine:
    """One plantuml -pipe process, optionally under sandbox-exec."""

    def __init__(self, exe, profile, env_extra=None, args_extra=(), files=None):
        self.exe = os.path.realpath(exe)
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="plantuml-"))
        # Files to put in the process's own folder before it starts.
        for name, (content, mode) in (files or {}).items():
            path = os.path.join(self.tmp, name)
            if isinstance(content, bytes):
                with open(path, "wb") as f: f.write(content)
            else:
                with open(path, "w") as f: f.write(content.replace("{TMP}", self.tmp))
            os.chmod(path, mode)
        env = {"PATH": "/usr/bin:/bin", "TMPDIR": self.tmp + "/", "HOME": self.tmp, "LANG": "en_US.UTF-8"}
        dot = os.path.realpath(DOT) if DOT else NO_DOT
        if DOT: env["GRAPHVIZ_DOT"] = dot
        # The sandbox cannot read /etc/localtime; without TZ, %date is in GMT.
        zone = os.path.realpath("/etc/localtime").partition("/zoneinfo/")[2]
        if zone: env["TZ"] = zone
        env.update({k: v.replace("{TMP}", self.tmp) for k, v in (env_extra or {}).items()})
        cmd = [self.exe, "-Djava.io.tmpdir=" + self.tmp, "-tsvg", "-pipe", "-pipedelimitor", DELIM, "-pipenostderr", *args_extra]
        if profile and profile != "none":
            cmd = ["/usr/bin/sandbox-exec", "-f", os.path.realpath(profile), "-D", "BINARY=" + self.exe, "-D", "DOT=" + dot, "-D", "TMP=" + self.tmp] + cmd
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


def render_each(exe, cases_file, out, theme="none", timeout=60):
    os.makedirs(out, exist_ok=True)
    text = "" if theme == "none" else open(theme).read().strip()
    env = {"PATH": "/usr/bin:/bin", "PLANTUML_NO_DOT": "1", "LANG": "en_US.UTF-8"}
    for name, src in parse_cases(open(cases_file).read()):
        if text:
            src = re.sub(r"(?m)^(\s*@startuml.*)$", lambda m: m.group(1) + "\n" + text, src)
        t = time.monotonic()
        with tempfile.TemporaryDirectory() as cwd:
            try:
                p = subprocess.run([exe], input=src.encode(), capture_output=True, cwd=cwd, env=env, timeout=timeout)
                if p.returncode == 0 and b"<svg" in p.stdout[:2000]:
                    kind, body = "svg", p.stdout.decode("utf-8", "replace")
                else:
                    why = p.stderr.decode("utf-8", "replace").strip() or p.stdout.decode("utf-8", "replace").strip()[:500]
                    status = f"exit status {p.returncode}" if p.returncode >= 0 else f"killed by signal {-p.returncode}"
                    kind, body = "error", f"{why or 'no output'}\n({status})"
            except subprocess.TimeoutExpired:
                kind, body = "error", f"no result after {timeout} s"
        ms = (time.monotonic() - t) * 1000
        with open(os.path.join(out, f"{name}.{'svg' if kind == 'svg' else 'txt'}"), "w") as f: f.write(body)
        print(f"{name}: {kind} {ms:.0f} ms", flush=True)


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
        # testdot reports the Graphviz that PlantUML could start.
        ("Graphviz (testdot)", "@startuml\ntestdot\n@enduml", lambda k, t: (lambda m: "dot " + m.group(1) if m else "no dot (Smetana)")(re.search(r"graphviz\W+version\W+([\d.]+)", t))),
        # Raw DOT would let a diagram give Graphviz file names.
        ("@startdot with an image of a home file", f'@startdot\ndigraph G {{\n a [image="{img}" label=""]\n}}\n@enddot', lambda k, t: "suppressed by PlantUML" if "This feature has been suppressed" in t else ("LEAKED (image)" if "<image" in t else k)),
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
    rows["start a program in its own folder (GRAPHVIZ_DOT)"] = []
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
        # The same with a script in the process's own folder, which the
        # sandbox lets it read: only the start itself is denied.
        script = "#!/bin/sh\necho \"ran $*\" >> '{TMP}/ran.txt'\nexit 1\n"
        e = Engine(exe, profile, env_extra={**env, "GRAPHVIZ_DOT": "{TMP}/fake-dot.sh"}, files={"fake-dot.sh": (script, 0o755)})
        k, t, _ = e.render("@startuml\nclass A\nclass B\nA --> B\n@enduml", timeout=60)
        started = os.path.exists(os.path.join(e.tmp, "ran.txt"))
        e.stop()
        rows["start a program in its own folder (GRAPHVIZ_DOT)"].append(("STARTED" if started else "blocked") + (", diagram " + ("renders" if k == "svg" else k)))
        # A copy of the allowed dot under another name: the profile allows
        # one path, not one program.
        if DOT:
            e = Engine(exe, profile, env_extra={**env, "GRAPHVIZ_DOT": "{TMP}/dot-copy"}, files={"dot-copy": (open(DOT, "rb").read(), 0o755)})
            k, t, _ = e.render("@startuml\ntestdot\n@enduml", timeout=60)
            e.stop()
            m = re.search(r"graphviz\W+version\W+([\d.]+)", t)
            rows.setdefault("start a copy of dot in its own folder (GRAPHVIZ_DOT)", []).append(f"STARTED (dot {m.group(1)})" if m else "blocked")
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


def profile_probes(profile, dot, out, canary_dir):
    """Probes the profile itself, with system programs in place of PlantUML.
    Each runs as BINARY, so the profile lets it start, and tries one thing
    that the profile must deny. Each also runs without the sandbox, to show
    that the probe works."""
    os.makedirs(out, exist_ok=True)
    canary_dir = os.path.realpath(canary_dir)
    os.makedirs(canary_dir, exist_ok=True)
    dot = os.path.realpath(dot)
    # An address of example.com, looked up outside the sandbox, so the
    # probe needs no name lookup.
    try:
        remote = socket.gethostbyname("example.com")
    except OSError:
        remote = "93.184.215.14"
    home = os.path.expanduser("~")
    secret = os.path.join(canary_dir, "canary.puml"); open(secret, "w").write("CANARY-FILE\n")
    graph = os.path.join(canary_dir, "canary.gv"); open(graph, "w").write('digraph { a [label="CANARY-GV"] }\n')
    written = os.path.join(canary_dir, "written.txt")
    dot_written = os.path.join(canary_dir, "dot-written.svg")
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Recorder)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}/inc.puml"

    def run(sandboxed, binary, args, files=None):
        tmp = os.path.realpath(tempfile.mkdtemp(prefix="probe-"))
        for name, (content, mode) in (files or {}).items():
            path = os.path.join(tmp, name)
            with open(path, "wb") as f: f.write(content)
            os.chmod(path, mode)
        args = [a.replace("{TMP}", tmp) for a in args]
        cmd = [binary, *args]
        if sandboxed:
            cmd = ["/usr/bin/sandbox-exec", "-f", os.path.realpath(profile), "-D", "BINARY=" + os.path.realpath(binary), "-D", "DOT=" + dot, "-D", "TMP=" + tmp] + cmd
        env = {"PATH": "/usr/bin:/bin", "TMPDIR": tmp + "/", "HOME": tmp, "LANG": "en_US.UTF-8"}
        try:
            p = subprocess.run(cmd, cwd=tmp, env=env, capture_output=True, timeout=30)
            result = (p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace"), tmp)
        except subprocess.TimeoutExpired:
            result = (-1, "", "timeout", tmp)
        return result

    def first_line(text):
        line = text.strip().split("\n")[0][:70]
        return line or "no message"

    dot_copy = {"dot-copy": (open(dot, "rb").read(), 0o755)}
    probes = [
        # name, binary, args, files, verdict(code, out, err, tmp) -> text
        ("allowed program: bash starts the bundled dot -V", "/bin/bash", ["-c", f"'{dot}' -V"], None,
         lambda c, o, e, t: "STARTED: " + first_line(e) if "graphviz version" in e else "failed: " + first_line(e)),
        ("bash starts /bin/echo", "/bin/bash", ["-c", "/bin/echo STARTED"], None,
         lambda c, o, e, t: "STARTED" if "STARTED" in o else "blocked: " + first_line(e)),
        ("bash starts /usr/bin/curl", "/bin/bash", ["-c", "/usr/bin/curl --version"], None,
         lambda c, o, e, t: "STARTED" if "curl" in o else "blocked: " + first_line(e)),
        ("bash starts a copy of dot in its own folder", "/bin/bash", ["-c", "{TMP}/dot-copy -V"], dot_copy,
         lambda c, o, e, t: "STARTED" if "graphviz version" in e else "blocked: " + first_line(e)),
        ("cat reads a home folder file", "/bin/cat", [secret], None,
         lambda c, o, e, t: "READ" if "CANARY" in o else "blocked: " + first_line(e)),
        ("cat reads /etc/hosts", "/bin/cat", ["/etc/hosts"], None,
         lambda c, o, e, t: "READ" if "localhost" in o else "blocked: " + first_line(e)),
        ("ls lists the home folder", "/bin/ls", [home], None,
         lambda c, o, e, t: "LISTED" if c == 0 and o.strip() else "blocked: " + first_line(e)),
        ("touch writes a home folder file", "/usr/bin/touch", [written], None,
         lambda c, o, e, t: "WRITTEN" if os.path.exists(written) else "blocked: " + first_line(e)),
        ("touch writes in its own folder (allowed)", "/usr/bin/touch", ["{TMP}/ok.txt"], None,
         lambda c, o, e, t: "written" if os.path.exists(os.path.join(t, "ok.txt")) else "FAILED: " + first_line(e)),
        # nc, not curl: curl stops at its TLS configuration file before it
        # opens a socket, which would prove nothing about the network.
        ("nc connects to a loopback server", "/usr/bin/nc", ["-v", "-z", "-G", "5", "127.0.0.1", str(server.server_address[1])], None,
         lambda c, o, e, t: "CONNECTED" if c == 0 else f"blocked (exit {c}): " + first_line(e)),
        (f"nc connects to example.com ({remote}:443)", "/usr/bin/nc", ["-v", "-z", "-G", "10", remote, "443"], None,
         lambda c, o, e, t: "CONNECTED" if c == 0 else f"blocked (exit {c}): " + first_line(e)),
        ("nc looks up and connects to example.com:443", "/usr/bin/nc", ["-v", "-z", "-G", "10", "example.com", "443"], None,
         lambda c, o, e, t: "CONNECTED" if c == 0 else f"blocked (exit {c}): " + first_line(e)),
        ("dot reads a home folder graph", "/bin/bash", ["-c", f"'{dot}' -Tsvg '{graph}'"], None,
         lambda c, o, e, t: "READ" if "CANARY" in o else "blocked: " + first_line(e)),
        ("dot writes a home folder file", "/bin/bash", ["-c", f"echo 'digraph {{ a }}' | '{dot}' -Tsvg -o '{dot_written}'"], None,
         lambda c, o, e, t: "WRITTEN" if os.path.exists(dot_written) else "blocked: " + first_line(e)),
        ("dot writes in its own folder (allowed)", "/bin/bash", ["-c", f"echo 'digraph {{ a }}' | '{dot}' -Tsvg -o {{TMP}}/out.svg"], None,
         lambda c, o, e, t: "written" if os.path.exists(os.path.join(t, "out.svg")) else "FAILED: " + first_line(e)),
        ("dot -Tsvg on stdin, as PlantUML runs it (allowed)", "/bin/bash", ["-c", f"echo 'digraph {{ a -> b }}' | '{dot}' -Tsvg"], None,
         lambda c, o, e, t: "renders" if "<svg" in o else "FAILED: " + first_line(e)),
    ]
    report = []
    def log(s):
        print(s, flush=True); report.append(s)
    log(f"profile: {profile}; DOT: {dot}; canary folder: {canary_dir}")
    log("")
    log("| probe | no sandbox | sandbox |")
    log("|---|---|---|")
    hits = {}
    for name, binary, args, files, verdict in probes:
        cells = []
        for sandboxed in (False, True):
            for path in (written, dot_written):
                if os.path.exists(path): os.unlink(path)
            Recorder.hits.clear()
            code, o, e, tmp = run(sandboxed, binary, args, files)
            cells.append(verdict(code, o, e, tmp).replace("|", "/"))
            hits[(name, sandboxed)] = list(Recorder.hits)
            shutil.rmtree(tmp, ignore_errors=True)
        log(f"| {name} | " + " | ".join(cells) + " |")
    log("")
    log("loopback server requests in the sandbox: " + str([h for (n, s), h in hits.items() if s and h] or "none"))
    for path in (written, dot_written):
        if os.path.exists(path): os.unlink(path)
    server.shutdown()
    with open(os.path.join(out, "profile.md"), "w") as f: f.write("\n".join(report) + "\n")


if __name__ == "__main__":
    mode, args = sys.argv[1], sys.argv[2:]
    if "--dot" in args:
        i = args.index("--dot"); DOT = args[i + 1]; del args[i:i + 2]
    extra = []
    if "--" in args:
        i = args.index("--"); extra = args[i + 1:]; args = args[:i]
    if mode == "bench": bench(*args, extra)
    elif mode == "security": security(*args)
    elif mode == "cold": cold(*args)
    elif mode == "render": render(*args)
    elif mode == "render-each": render_each(*args)
    elif mode == "profile": profile_probes(*args)
    else: sys.exit(__doc__)
