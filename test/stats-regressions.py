"""Exercise review statistics with disposable queues and no external services."""
import csv
import datetime
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor

REDPEN = Path(sys.argv.pop(1)).resolve() if len(sys.argv) > 1 else Path(__file__).resolve().parents[1] / "redpen"
LEGACY = "timestamp machine repo branch diff_lines high_stakes opus_ran outcome findings_high findings_medium findings_low wall_secs".split()
EXTRA = ["queue_wait_secs", "repo_path", "report", "verdict"]


class StatsTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.queue = root / "queue"
        self.logs = self.queue / "logs"
        self.metrics = self.logs / "review-metrics.csv"
        self.env = dict(os.environ, HOME=str(root), REVIEW_CONFIG=str(root / "config"),
                        REVIEW_QUEUE_DIR=str(self.queue), REVIEW_REPORT_DIR=str(root / "reviews"))
        self.now = int(time.time())

    def date(self, days=0):
        return datetime.datetime.fromtimestamp(self.now - days * 86400, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    def stats(self, days=7):
        raw = subprocess.check_output([REDPEN, "stats", "--json", "--days", str(days)], env=self.env, timeout=10)
        return json.loads(raw)

    def helper(self, command, *args):
        script = 'source "$1"; shift; resolve_config; METRICS_CSV="$QUEUE_DIR/logs/review-metrics.csv"; ' + command
        return subprocess.check_output(["/bin/bash", "-c", script, "_", REDPEN, *args], env=self.env, timeout=15)

    def worker(self, label, project):
        work = self.queue / "processing" / (".run." + label)
        work.mkdir(parents=True)
        job = "job-" + "a" * 64 + ".md"
        (work / "claimed-name").write_text(job)
        (work / "job.snapshot").write_text(f"---\nrepo: {project}\n---\n")
        owner = (work / "owner.lock").open("wb")
        self.addCleanup(owner.close)
        fcntl.flock(owner, fcntl.LOCK_EX)
        return work, owner

    def test_empty_stats_are_read_only(self):
        view = self.stats()
        self.assertEqual(view["all"]["completed"], 0)
        self.assertIsNone(view["all"]["queue_wait_median_secs"])
        self.assertIsNone(view["all"]["duration_median_secs"])
        self.assertEqual(view["projects"], [])
        self.assertFalse(self.queue.exists())
        rejected = subprocess.run([REDPEN, "stats", "--json", "--days", "31"], env=self.env, capture_output=True)
        self.assertEqual(rejected.returncode, 2)

    def test_windows_queues_and_feedback(self):
        self.logs.mkdir(parents=True)
        with self.metrics.open("w", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(LEGACY + EXTRA)
            for days, repo, name, wait, run in [(0, "/a/shop", "one.md", "0", "60"), (3, "/a/shop", "two.md", "600", "40"),
                                                (9, "/b/shop", "three.md", "10", "80"), (40, "/a/shop", "old.md", "1", "2")]:
                writer.writerow([self.date(days), "host", "shop", "work", 4, "false", "false", "done", 0, 0, 1, run,
                                 wait, repo, name, "findings"])
            writer.writerow([self.date(), "host", "shop", "work", 4, "false", "false", "done", 0, 0, 0, 90])
            writer.writerow([self.date(), "host", "shop", "work", 4, "false", "false", "failed", 0, 0, 0, 3])
        with (self.logs / "finding-feedback.csv").open("w", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow("timestamp repo branch report reviewer verdict finding".split())
            for days, name, verdict in [(1, "one.md", "valid"), (2, "one.md", "noise"), (6, "old.md", "intentional"),
                                        (0, "legacy.md", "invalid"), (8, "old.md", "valid"), (40, "old.md", "invalid")]:
                writer.writerow([self.date(days), "/a/shop", "work", name, "claude", verdict, "sample"])
        for sub, project in [("inbox", "/a/shop"), ("processing", "/a/shop"), ("deferred", "/b/shop")]:
            path = self.queue / sub
            path.mkdir()
            job = path / "job.md"
            job.write_text(f"---\nrepo: {project}\neligible_after: {self.now + 100}\n---\n")
            os.utime(job, (self.now - 30, self.now - 30))
        (self.queue / "inbox" / "link.md").symlink_to(self.queue / "processing" / "job.md")
        os.mkfifo(self.queue / "inbox" / "pipe.md")
        self.worker("live", "/a/shop")
        week = self.stats()
        all_rows = week["all"]
        self.assertEqual([all_rows[k] for k in ("completed", "running", "ready", "deferred")], [3, 1, 1, 1])
        self.assertEqual([all_rows[k] for k in ("queue_wait_median_secs", "queue_wait_samples", "duration_median_secs")], [300, 2, 60])
        self.assertEqual(all_rows["oldest_ready_at"], self.date(30 / 86400))
        self.assertEqual(all_rows["next_eligible_at"], self.date(-100 / 86400))
        self.assertEqual(all_rows["feedback"], dict(reviewed=4, confirmed=1, invalid=1, intentional=1, noise=1))
        groups = {p["project"]: p for p in week["projects"]}
        self.assertEqual(set(groups), {"/a/shop", "/b/shop", "shop (legacy name only)"})
        self.assertEqual(groups["/b/shop"]["deferred"], 1)
        self.assertEqual(groups["shop (legacy name only)"]["queue_wait_samples"], 0)
        rows = {r["report"]: r for r in week["reviews"]}
        self.assertEqual(rows["one.md"]["feedback"]["confirmed"], 1)
        self.assertEqual(rows["old.md"]["completed_at"], self.date(40))
        self.assertEqual(rows["old.md"]["feedback_at"], self.date(6))
        self.assertIsNone(rows["legacy.md"]["completed_at"])
        self.assertIsNone(rows["two.md"]["feedback"])
        self.assertIsNone(rows[None]["queue_wait_secs"])
        self.assertIsNone(rows[None]["outcome"])
        month = self.stats(30)["all"]
        self.assertEqual((month["completed"], month["queue_wait_median_secs"], month["feedback"]["confirmed"]), (4, 10, 2))

    def test_running_follows_ownership_through_publication(self):
        active, owner = self.worker("active", "/real")
        processing = active.parent
        name = (active / "claimed-name").read_text()
        (processing / name).write_bytes((active / "job.snapshot").read_bytes())
        (processing / "orphan.md").write_text("---\nrepo: /orphan\n---\n")
        idle, idle_owner = self.worker("abandoned", "/abandoned")
        idle_owner.close()
        (processing / ".run.symlink").symlink_to(active)
        probe, _ = self.worker("probe", "/pending")
        (probe / "claimed-name").unlink()
        unsafe, _ = self.worker("unsafe", "/outside")
        (unsafe / "job.snapshot").unlink()
        (unsafe / "job.snapshot").symlink_to(active / "job.snapshot")
        self.assertEqual(self.stats()["all"]["running"], 1)
        done = self.queue / "done"
        done.mkdir()
        (processing / name).rename(done / name)
        snapshot = self.stats()
        self.assertEqual([(p["project"], p["running"]) for p in snapshot["projects"]], [("real", 1)])
        self.assertTrue((idle / "job.snapshot").exists())
        owner.close()
        self.assertEqual(self.stats()["all"]["running"], 0)

    def test_concurrent_upgrade_append_and_retention(self):
        self.logs.mkdir(parents=True)
        with self.metrics.open("w", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(LEGACY)
            writer.writerow([self.date(), "old", "shop", "work", 4, "false", "false", "done", 0, 0, 0, 40])
        def append(n):
            self.helper('JOB_REPO="/a/shop"; JOB_BRANCH="$1"; REPORT_FILE="$1.md"; '
                        'QUEUE_WAIT_SECS=17; START_TS=$(date +%s); CLEAN=true; append_metrics done', str(n))
        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(append, range(12)))
        with self.metrics.open(newline="") as handle:
            rows = list(csv.reader(handle))
        self.assertEqual(rows[0], LEGACY + EXTRA)
        self.assertTrue(all(len(r) == len(rows[0]) for r in rows))
        self.assertEqual(rows[1][-4:], [""] * 4)
        self.assertEqual({r[-2] for r in rows[2:]}, {f"{n}.md" for n in range(12)})
        self.assertEqual(self.stats()["all"]["queue_wait_samples"], 12)
        # With retention and appends racing, every new row is newer than every removable row.
        with ThreadPoolExecutor(max_workers=8) as pool:
            capped = pool.submit(self.helper, "metrics_csv cap 12")
            list(pool.map(append, range(12, 18)))
            capped.result()
        with self.metrics.open(newline="") as handle:
            rows = list(csv.DictReader(handle))
        self.assertTrue({f"{n}.md" for n in range(12, 18)} <= {row["report"] for row in rows})
        self.helper("metrics_csv cap 0")
        self.assertEqual(self.metrics.read_text().splitlines(), [",".join(LEGACY + EXTRA)])


if __name__ == "__main__":
    unittest.main()
