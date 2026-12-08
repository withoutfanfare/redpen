"""Exercise real worker admission and shutdown using only disposable queues and a gated reviewer."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

script = str(Path(sys.argv[1]).resolve())
stub = '''#!{python}
import os, pathlib, re, signal, sys, time
root = pathlib.Path(os.environ["HOME"])
name = re.search(r"^\\+job-(\\w+)$", sys.stdin.read(), re.M).group(1)
if name == "stop1":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
(root / ("started-" + name)).write_text(str(os.getpid()))
deadline = time.monotonic() + 40
while not (root / ("release-" + name)).exists():
    if time.monotonic() > deadline:
        raise SystemExit(2)
    time.sleep(.025)
print("No actionable findings.\\nVERDICT: CLEAN")
'''


def until(predicate, message, seconds=15):
    deadline = time.monotonic() + seconds
    while not predicate():
        assert time.monotonic() < deadline, message
        time.sleep(.03)


with TemporaryDirectory() as temporary:
    home = Path(temporary)
    q = home / "queue"
    for sub in ("inbox", "diffs", "deferred"):
        (q / sub).mkdir(parents=True)
    reviewer = home / ".local/bin/claude"
    reviewer.parent.mkdir(parents=True)
    reviewer.write_text(stub.format(python=sys.executable))
    reviewer.chmod(0o700)
    config = home / "config.sh"
    env = dict(os.environ, HOME=temporary, REVIEW_CONFIG=str(config),
               PATH=str(reviewer.parent) + os.pathsep + os.environ["PATH"],
               REVIEW_QUEUE_DIR=str(q), REVIEW_REPORT_DIR=str(home / "reports"))
    processes = []

    def configure(value):
        config.write_text('REVIEW_MAX_WORKERS="' + value + '"\nREVIEW_USE_CODEX=false\n')

    def job(name, checkout, sub="inbox", eligible=0):
        patch = q / ("diffs/" + name + ".diff")
        patch.write_text("diff --git a/app b/app\n+job-" + name + "\n")
        descriptor = q / sub / (name + ".md")
        descriptor.write_text("---\nrepo: /fixture\nworktree: /fixture/" + checkout +
                              "\nbranch: branch-" + name + "\ndiff_file: " + str(patch) +
                              "\ndiff_hash: " + hashlib.sha256(patch.read_bytes()).hexdigest() +
                              "\neligible_after: " + str(eligible) + "\n---\n")

    def run():
        process = subprocess.Popen([script, "run"], env=env)
        processes.append(process)
        return process

    def started(name):
        return (home / ("started-" + name)).exists()

    def release(*names):
        for name in names:
            (home / ("release-" + name)).touch()

    def done(name):
        stem = hashlib.sha256((name + ".md").encode()).hexdigest()
        return (q / "done" / ("job-" + stem + ".md")).is_file()

    try:
        configure("2")
        job("A1", "a")
        os.utime(q / "inbox/A1.md", (time.time() - 120,) * 2)
        job("A2", "a")
        # Hold the unsuccessful probe for A2 in a process slot after its claim
        # decision, then let the watcher observe B before that slot is freed.
        probe = home / "pause-probe"
        probe.write_text('#!/bin/sh\ntouch "$HOME/empty-probe"\nwhile [ ! -f "$HOME/resume-probe" ]; do sleep .05; done\n')
        probe.chmod(0o700)
        env["REDPEN_TEST_AFTER_EMPTY_CLAIM"] = str(probe)
        run()
        until(lambda: started("A1") and (home / "empty-probe").exists(), "blocked checkout probe did not start")
        job("B", "b")
        time.sleep(1.2)
        (home / "resume-probe").touch()
        until(lambda: started("B"), "vacant slot missed a new checkout")
        job("C", "c")
        job("D", "d")
        job("E", "e")
        job("future", "z", "deferred", int(time.time()) + 3600)
        # A simultaneous manual invocation must see the watcher's reservations.
        assert run().wait(timeout=12) == 0
        assert not any(started(n) for n in ("A2", "C", "D", "E", "future"))
        configure("4")
        until(lambda: started("C") and started("D"), "raising the limit did not fill four slots")
        assert not started("E") and not started("A2")
        configure("1")
        release("A1", "C", "D")
        until(lambda: all(done(n) for n in ("A1", "C", "D")), "lowering the limit interrupted active reviews")
        assert run().wait(timeout=12) == 0
        assert not started("E") and not started("A2"), "lowered limit admitted excess reviews"
        release("B")
        until(lambda: started("A2"), "second job in checkout a did not resume")
        assert not started("E"), "later checkout overtook the oldest runnable job"
        release("A2", "E")
        for p in processes:
            assert p.wait(timeout=15) == 0
        assert all(done(n) for n in ("A1", "A2", "B", "C", "D", "E"))
        assert (q / "deferred/future.md").exists() and not started("future")
        stats = json.loads(subprocess.check_output([script, "stats", "--json"], env=env))
        assert stats["all"]["queue_wait_samples"] == 6
        first = next(row for row in stats["reviews"] if row["branch"] == "branch-A1")
        assert first["queue_wait_secs"] >= 120 and first["duration_secs"] < 120

        # A separate worker can finish without changing this watcher's inbox.
        configure("2")
        job("outside", "a")
        outside = subprocess.Popen(["/bin/bash", "-c", 'source "$1"; run_one_job initial "$2"',
                                    "_", script, str(q)], env=env)
        processes.append(outside)
        until(lambda: started("outside"), "external worker did not claim")
        job("held", "b")
        local = run()
        until(lambda: started("held"), "watcher did not claim alongside another worker")
        job("later", "c")
        time.sleep(1.2)
        assert not started("later")
        release("outside")
        assert outside.wait(timeout=12) == 0
        until(lambda: started("later"), "another worker's released slot was missed")
        release("held", "later")
        assert local.wait(timeout=12) == 0

        configure("bogus")
        job("stop1", "a")
        job("stop2", "b")
        watcher = run()
        until(lambda: started("stop1"), "invalid limit failed to fall back to one")
        assert run().wait(timeout=12) == 0
        assert not started("stop2")
        model_pid = int((home / "started-stop1").read_text())
        watcher.terminate()
        assert watcher.wait(timeout=10) == 143
        try:
            os.kill(model_pid, 0)
        except ProcessLookupError:
            pass
        else:
            raise AssertionError("watcher shutdown left the model running")
        assert not list((q / "processing").glob(".run.*"))
        assert "interrupted" in next((q / "failed").glob("*.md")).read_text()
        release("stop2")
        assert run().wait(timeout=15) == 0 and done("stop2")
        print("Worker limits, live changes, checkout ordering, refill, cooldown and shutdown passed")
    finally:
        for p in processes:
            if p.poll() is None:
                p.terminate()
                p.wait(timeout=10)
