"""Spike: checks how `plantuml -pipe` behaves with a stream of diagrams.

It starts one process, writes one diagram at a time to stdin, and reads
stdout until the delimiter. This shows whether the output of each diagram
arrives before the next diagram is sent (flushed per diagram).

Usage: python3 -I pipe_probe.py <plantuml> [extra args...]
With PROFILE=<file.sb> set, it runs plantuml under sandbox-exec with that
profile and -D BINARY=<plantuml> -D TMP=<PLANTUML_TMP or /tmp>.
"""
import os
import select
import subprocess
import sys
import time

DELIM = b"<<<DS-END>>>"

def main():
    exe, extra = os.path.realpath(sys.argv[1]), sys.argv[2:]
    cmd = [exe, "-tsvg", "-pipe", "-pipedelimitor", DELIM.decode(), "-pipenostderr"] + extra
    if os.environ.get("PROFILE"):
        tmp = os.environ.get("PLANTUML_TMP", "/tmp")
        tmp = os.path.realpath(tmp)
        cmd = ["/usr/bin/sandbox-exec", "-f", os.environ["PROFILE"], "-D", "BINARY=" + exe, "-D", "TMP=" + tmp] + cmd[:1] + ["-Djava.io.tmpdir=" + tmp] + cmd[1:]
        os.environ["TMPDIR"] = tmp + "/"
    t0 = time.monotonic()
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    sources = [
        "@startuml\nA -> B\n@enduml\n",
        "@startuml\nfoo bar baz(\n@enduml\n",
        "A -> B : no start line\n",
        "@startuml\nC -> D\n@enduml\n",
        "@startmindmap\n* a\n** b\n@endmindmap\n",
    ]
    buf = b""
    for i, src in enumerate(sources):
        t = time.monotonic()
        p.stdin.write(src.encode()); p.stdin.flush()
        while DELIM not in buf:
            r, _, _ = select.select([p.stdout], [], [], 30 if i == 0 else 3)
            if not r:
                print(f"diagram {i}: no delimiter within 3 s; got {len(buf)} bytes: {buf[:200]!r}")
                break
            chunk = os.read(p.stdout.fileno(), 65536)
            if not chunk:
                print(f"diagram {i}: stdout closed; stderr={p.stderr.read()[:3000].decode('utf-8', 'replace')}"); return
            buf += chunk
        out, _, buf = buf.partition(DELIM)
        text = out.decode("utf-8", "replace")
        kind = "svg" if "<svg" in text else "other"
        err = "error-image" if "[From " in text or "Syntax Error" in text else ""
        print(f"diagram {i}: {(time.monotonic()-t)*1000:.0f} ms, {len(out)} bytes, {kind} {err}, starts {text.strip()[:60]!r}")
    p.stdin.close()
    rest = p.stdout.read()
    print(f"after close: {len(rest)} more bytes; exit {p.wait()}; total {(time.monotonic()-t0)*1000:.0f} ms")
    print("stderr:", p.stderr.read()[:800].decode("utf-8", "replace"))

main()
