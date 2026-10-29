"""Spike: removes one allowance at a time from plantuml-native.sb and checks
whether a small set of diagrams still renders. An allowance that can go
without a failure is a candidate to remove from the profile.

Usage: python3 -I ablate.py <plantuml> <scratch dir> [reference profile]
With a reference profile, the outputs of plantuml-native.sb are first
compared with the outputs under that profile (for example a wider one).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import native_spike as n  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))
PROFILE = open(os.path.join(HERE, "../../Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb")).read()

# Each entry: a label and the exact text to remove from the profile.
RULES = [
    ("read / (data)", '(allow file-read-data (literal "/"))'),
    ("/System/Library/Fonts", '  (subpath "/System/Library/Fonts")\n'),
    ("/Library/Fonts", '\n  (subpath "/Library/Fonts")'),
    ("random devices", '(allow file-read* (literal "/dev/urandom") (literal "/dev/random"))'),
    ("/dev metadata", '(allow file-read-metadata (literal "/dev"))'),
    ("sysctl list", '(allow sysctl-read\n'),
] + [(f"sysctl {name}", f'\n  (sysctl-name "{name}")') for name in ("hw.memsize", "hw.pagesize_compat")]

CASES = [
    ("sequence", "@startuml\nAlice -> Bob : hello\n@enduml"),
    ("class", "@startuml\nclass A {\n +x: int\n}\nclass B\nA --> B\n@enduml"),
    ("c4", "@startuml\n!include <C4/C4_Container>\nPerson(u, \"User\")\nContainer(e, \"Editor\", \"Swift\")\nRel(u, e, \"Uses\")\n@enduml"),
    ("gantt", "@startgantt\nProject starts 2026-10-01\n[Build] lasts 5 days\n@endgantt"),
    ("emoji", "@startuml\nAlice -> Bob : <:smile:> <&heart>\n@enduml"),
    ("date", "@startuml\nAlice -> Bob : %date(\"yyyy z\")\n@enduml"),
    ("font", "@startuml\nskinparam defaultFontName Helvetica Neue\nAlice -> Bob : Hello Wörld\n@enduml"),
    ("syntax error", "@startuml\nAlice -> Bob\nthis is not valid\n@enduml"),
]


def check(exe, profile_path, reference=None):
    e = n.Engine(exe, profile_path)
    results = []
    outputs = {}
    for name, src in CASES:
        k, t, _ = e.render(src, timeout=60)
        ok = (k == "error") if name == "syntax error" else (k == "svg")
        outputs[name] = t
        if ok and reference is not None and reference.get(name) != t:
            results.append(name + " (output differs)")
        results.append(name if not ok else None)
        if k == "failed":
            results += ["(process died)"]
            break
    e.stop()
    failures = [r for r in results if r]
    return (failures, outputs) if reference is None else failures


def main():
    exe, scratch = sys.argv[1], sys.argv[2]
    os.makedirs(scratch, exist_ok=True)
    base = os.path.join(scratch, "full.sb")
    open(base, "w").write(PROFILE)
    if len(sys.argv) > 3:
        _, wide = check(exe, sys.argv[3])
        print(f"profile against {os.path.basename(sys.argv[3])}: {check(exe, base, wide) or 'same output'}")
    failures, reference = check(exe, base)
    again = check(exe, base, reference)
    print(f"full profile: failures {failures or 'none'}; second run against first: {again or 'same'}; {n.load()}")
    for label, text in RULES:
        if text not in PROFILE:
            print(f"{label}: rule text not found"); continue
        if label == "sysctl list":
            start = PROFILE.index(text); end = PROFILE.index("\n\n", start)
            variant = PROFILE[:start] + PROFILE[end:]
        else:
            variant = PROFILE.replace(text, "")
        path = os.path.join(scratch, label.replace(" ", "-").replace("/", "_") + ".sb")
        open(path, "w").write(variant)
        failures = check(exe, path, reference)
        print(f"without {label}: failures {failures or 'none'}, {n.load()}")


main()
