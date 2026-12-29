#!/usr/bin/env python3
"""Checks every model with TLC: with all fixes in, each property must hold; without one of them, the
property it is for must fail (so the model still sees that bug). Usage: check.py path/to/tla2tools.jar"""
import concurrent.futures as cf, pathlib, re, subprocess, sys, tempfile

here = pathlib.Path(__file__).resolve().parent
# model: (constants, invariants, action properties, {fix: the property that fails without it})
MODELS = {
    "Messages": ("Msgs = {m1, m2}", ["UnsentStaysUnsent", "ResendArrives", "DeliveredShows"], ["FlushTakesAll"],
                 {"resend": "ResendArrives", "doubt": "UnsentStaysUnsent", "early": "DeliveredShows", "fetched": "UnsentStaysUnsent", "flush": "FlushTakesAll"}),
    "Order": ("N = 3", ["SameOnBoth", "StopArrives"], [], {"queue": "SameOnBoth", "rollback": "SameOnBoth", "stop": "StopArrives"}),
    "Refresh": ("Changes = 2", ["ShowsTheServer", "KeptWhileOn"], [],
                {"newest": "ShowsTheServer", "hello": "ShowsTheServer", "confirmed": "KeptWhileOn"}),
    "Couple": ("Names = {ann, bob, cat} Phones = {1, 2, 3} Macs = {m1, m2}", ["TwoPeople", "NoGhosts", "RightSession", "RemovedHearsNothing"], [],
               {"recheck": "NoGhosts", "codes": "NoGhosts", "numbers": "RightSession", "sockets": "RemovedHearsNothing"}),
    "Photos": ("Ids = {1, 2}", ["ViewOnce", "SentOnce", "Openable"], [],
               {"tell": "ViewOnce", "retry": "SentOnce", "key": "Openable", "save": "Openable"}),
    "Reset": ("", ["Forgotten", "SignsAsMe"], [], {"lock": "Forgotten", "key": "SignsAsMe"}),
    "Nearby": ("", [], ["BothTapped"], {"both": "BothTapped"}),
}

def tlc(jar, model, fixes, only=None):
    constants, invariants, properties, _ = MODELS[model]
    with tempfile.TemporaryDirectory() as tmp:
        cfg = pathlib.Path(tmp, model + ".cfg")
        pick = lambda names: [n for n in names if only in (None, n)]
        lines = ["SPECIFICATION Spec", "CHECK_DEADLOCK FALSE", f"CONSTANT Fixes = {{{', '.join(chr(34) + f + chr(34) for f in sorted(fixes))}}}"]
        lines += [f"CONSTANT {c}" for c in re.findall(r"\w+ = (?:\{.*?\}|\d+)", constants)]
        lines += [f"INVARIANT {n}" for n in pick(invariants)] + [f"PROPERTY {n}" for n in pick(properties)]
        cfg.write_text("\n".join(lines))
        run = subprocess.run(["java", "-XX:+UseParallelGC", "-Xmx3g", "-cp", jar, "tlc2.TLC", "-workers", "2", "-noGenerateSpecTE", "-metadir", tmp + "/states", "-config", str(cfg), str(here / (model + ".tla"))],
                             capture_output=True, text=True, cwd=tmp, timeout=300)
    out = run.stdout + run.stderr
    states = re.findall(r"([\d,]+) distinct states found", out)
    broken = re.search(r"(?:Invariant|property) (\w+) (?:is|was) violated", out)
    return run.returncode, broken and broken[1], states[-1] if states else "?", out

def main():
    jar = str(pathlib.Path(sys.argv[1]).resolve())
    only = sys.argv[2:]
    jobs = []
    with cf.ThreadPoolExecutor(2) as pool:
        for model, (_, _, _, fixes) in MODELS.items():
            if only and model not in only: continue
            jobs.append((model, None, None, pool.submit(tlc, jar, model, set(fixes))))
            for fix, prop in fixes.items():
                jobs.append((model, fix, prop, pool.submit(tlc, jar, model, set(fixes) - {fix}, prop)))
        bad = 0
        for model, fix, prop, job in jobs:
            code, broken, states, out = job.result()
            ok = (code == 0) if fix is None else code != 0 and ("violated" in out)
            bad += not ok
            name = f"{model}, everything fixed" if fix is None else f"{model} without '{fix}' breaks {prop}"
            print(f"{'ok  ' if ok else 'FAIL'} {name} ({states} states)", flush=True)
            if not ok or "-v" in sys.argv: print(out[-6000:])
    sys.exit(bool(bad))
main()
