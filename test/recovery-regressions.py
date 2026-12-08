"""Disposable regressions for capture warnings and September review follow-ups."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

REDPEN = Path(__file__).resolve().parents[1] / "redpen"


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.queue = self.root / "q"
        for sub in ("inbox", "deferred", "failed", "dismissed", "diffs", "logs"):
            (self.queue / sub).mkdir(parents=True, mode=0o700)
        self.config = self.root / "config"
        self.config.write_text('REVIEW_BASE_BRANCH="main"\nREVIEW_COOLDOWN_MINS="0"\n')
        # A temporary HOME keeps the developer's global Git ignore rules out of what capture sees.
        self.env = dict(os.environ, HOME=str(self.root), XDG_CONFIG_HOME=str(self.root / ".config"), REVIEW_CONFIG=str(self.config), REVIEW_QUEUE_DIR=str(self.queue), REVIEW_REPORT_DIR=str(self.root / "reports"))
        for args in (("init", "-qb", "main"), ("config", "user.email", "test@example.invalid"), ("config", "user.name", "Test")):
            self.git(*args)
        (self.repo / "app.txt").write_text("original\n")
        self.git("add", ".")
        self.git("commit", "-qm", "base")
        self.git("checkout", "-qb", "work")

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.repo), *args], env=self.env, check=True, capture_output=True)

    def cli(self, *args, **kwargs):
        return subprocess.run([str(REDPEN), *args], env=self.env, capture_output=True, text=True, timeout=20, **kwargs)

    def helper(self, command, *args, env=None):
        return subprocess.run(["/bin/bash", "-c", 'source "$1"; resolve_config; shift; ' + command, "_", str(REDPEN), *args], env=env or self.env, capture_output=True, text=True, timeout=20)

    def request(self):
        result = self.helper('capture_requests create "$1" session false', str(self.repo))
        self.assertEqual(result.returncode, 0, result.stderr)
        return self.queue / "capture-requests" / result.stdout.split()[0]

    def wrapper(self, code):
        folder = self.root / "bin"
        folder.mkdir(exist_ok=True)
        wrapper = folder / "git"
        wrapper.write_text("#!" + sys.executable + "\nimport os,sys,time,pathlib\n" + code + "\nos.execv(" + repr(shutil.which("git")) + ", [" + repr(shutil.which("git")) + ", *sys.argv[1:]])\n")
        wrapper.chmod(0o700)
        return dict(self.env, PATH=str(folder) + os.pathsep + self.env["PATH"])

    def test_capture_withholds_credentials_and_records_uncommitted_work(self):
        for name in ("AppSecrets.json", ".ENV", "ID_RSA", ".npmrc", "auth.json", "STORE.P12"):
            (self.repo / name).write_text("PRIVATE FIXTURE")
        (self.repo / "extra.txt").write_text("public fixture")
        result = self.cli("capture", "--project", str(self.repo), "--now")
        self.assertEqual(result.returncode, 0, result.stderr)
        job = next((self.queue / "inbox").glob("*.md")).read_text()
        self.assertIn("committed_only: false", job)
        patch = next((self.queue / "diffs").glob("*.diff")).read_text()
        self.assertNotIn("PRIVATE FIXTURE", patch)
        self.assertIn(".ENV, .npmrc, AppSecrets.json", patch)

    def test_diff_format_is_stable_under_local_git_settings(self):
        (self.repo / "café.txt").write_text("reviewable")
        self.git("add", ".")
        self.git("commit", "-qm", "unicode")
        for key, value in (("color.ui", "always"), ("diff.external", "false"), ("diff.noprefix", "true")):
            self.git("config", key, value)
        result = self.cli("capture", "--project", str(self.repo), "--now")
        self.assertEqual(result.returncode, 0, result.stderr)
        patch = next((self.queue / "diffs").glob("*.diff")).read_text()
        self.assertIn("diff --git a/café.txt b/café.txt", patch)
        self.assertNotIn("\x1b", patch)
        self.assertIn("committed_only: true", next((self.queue / "inbox").glob("*.md")).read_text())

    def test_missing_untracked_file_does_not_abort_snapshot(self):
        result = self.helper('printf "missing\\0" | create_untracked_snapshots "$1" 1000', str(self.root))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [])

    def test_deleted_checkout_is_a_quiet_hook_skip(self):
        self.cli("hook", input=json.dumps({"cwd": str(self.root / "gone")}))
        self.assertFalse((self.queue / "logs/hook-errors.log").exists())

    def test_bare_worktree_records_real_common_directory(self):
        bare = self.root / "project.git"
        self.git("clone", "-q", "--bare", str(self.repo), str(bare))
        worktree = self.root / "linked"
        self.git("--git-dir=" + str(bare), "worktree", "add", "-qb", "linked", str(worktree), "main")
        (worktree / "app.txt").write_text("changed")
        self.cli("capture", "--project", str(worktree), "--now")
        job = next((self.queue / "inbox").glob("*.md")).read_text()
        self.assertIn("repo: " + str(bare.resolve()) + "\n", job)

    def test_since_note_does_not_enqueue_a_second_review(self):
        (self.repo / "new.txt").write_text("one change")
        self.cli("capture", "--project", str(self.repo), "--now")
        job = next((self.queue / "inbox").glob("*.md"))
        (self.queue / "done").mkdir(exist_ok=True)
        job.rename(self.queue / "done" / job.name)
        head = self.git("rev-parse", "HEAD").stdout.decode().strip()
        (self.queue / "logs/review-memory.csv").write_text(
            "timestamp,repo,branch,head,review,finding\n"
            f"2026-01-01T00:00:00Z,{self.repo.resolve()},work,{head},job-1,\n")
        self.cli("capture", "--project", str(self.repo), "--now")
        self.assertEqual(list((self.queue / "inbox").glob("*.md")), [])

    def test_tidy_clears_only_old_private_snapshot_folders(self):
        old = self.queue / "diffs/.hook-snap.ABC123"
        new = self.queue / "diffs/.hook-snap.DEF456"
        for path in (old, new):
            path.mkdir(mode=0o700)
            (path / "copy.txt").write_text("temporary")
        os.utime(old, (time.time() - 10 * 86400,) * 2)
        self.cli("tidy")
        self.assertFalse(old.exists())
        self.assertTrue(new.exists())

    def test_stale_capture_is_retired_even_when_the_checkout_still_exists(self):
        request = self.request()
        record = json.loads(request.read_text())
        record["created"] = int(time.time()) - 10 * 86400
        request.write_text(json.dumps(record))
        result = self.helper('capture_requests read "$1"', request.name)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("expired", result.stderr)
        self.assertFalse(request.exists())

    def test_many_small_files_share_git_diff_processes(self):
        for n in range(100):
            (self.repo / f"tracked{n}.txt").write_text("tracked")
        self.git("add", ".")
        self.git("commit", "-qm", "tracked files")
        for n in range(100):
            (self.repo / f"new{n}.txt").write_text(f"new text {n}")
        log = self.root / "calls"
        env = self.wrapper("if 'diff' in sys.argv: open(" + repr(str(log)) + ", 'a').write('diff\\n')")
        result = subprocess.run([str(REDPEN), "capture", "--project", str(self.repo), "--now"],
                                env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        patch = next((self.queue / "diffs").glob("*.diff")).read_text()
        self.assertEqual(patch.count("diff --git "), 200)
        self.assertIn("diff --git a/new99.txt b/new99.txt", patch)
        self.assertLess(len(log.read_text().splitlines()), 20)

    def test_committed_capture_binds_sanitised_pr_repository(self):
        self.git("remote", "add", "origin", str(self.repo))
        (self.repo / "app.txt").write_text("reviewed")
        self.git("commit", "-qam", "work")
        env = self.wrapper("if sys.argv[-3:] == ['remote', 'get-url', 'origin']: "
                           "print('https://fixture-user@github.com/Owner/Project.git'); sys.exit(0)")
        result = subprocess.run([str(REDPEN), "capture", "--project", str(self.repo), "--now"],
                                capture_output=True, text=True, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        job = next((self.queue / "inbox").glob("*.md")).read_text()
        self.assertIn("pr_origin: github.com/owner/project", job)
        self.assertNotIn("fixture-user", job)

    def test_snapshot_cleanup_does_not_depend_on_bsd_stat(self):
        home = self.root / "home"
        bin_dir = home / ".local/bin"
        bin_dir.mkdir(parents=True)
        stub = bin_dir / "stat"
        stub.write_text('#!/bin/sh\nif [ "$1" = -f ]; then echo "File: fixture"; exit 1; fi\nexec /usr/bin/stat "$@"\n')
        stub.chmod(0o700)
        (self.repo / "new.txt").write_text("snapshot")
        result = subprocess.run([str(REDPEN), "capture", "--project", str(self.repo), "--now"],
                                env=dict(self.env, HOME=str(home)), capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(list((self.queue / "inbox").glob("*.md"))), 1)
        self.assertEqual(list((self.queue / "diffs").glob(".hook-snap.*")), [])

    def test_staged_and_committed_deletions_are_captured(self):
        self.git("rm", "app.txt")
        result = self.cli("capture", "--project", str(self.repo))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("-original", next((self.queue / "diffs").glob("*.diff")).read_text())
        self.git("checkout", "-qb", "feature")
        self.git("commit", "-qm", "delete")
        result = self.cli("capture", "--project", str(self.repo))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.queue / "logs/hook-errors.log").exists())

    def test_explicit_capture_is_durable_before_first_git(self):
        marker = self.root / "git-started"
        env = self.wrapper("pathlib.Path(" + repr(str(marker)) + ").touch()\ntime.sleep(30)")
        process = subprocess.Popen([str(REDPEN), "capture", "--project", str(self.repo)], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            deadline = time.monotonic() + 5
            while not marker.exists() and time.monotonic() < deadline:
                time.sleep(.02)
            self.assertTrue(marker.exists())
            self.assertEqual(len(list((self.queue / "capture-requests").glob("*.json"))), 1)
        finally:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()

    def test_slow_recovery_finishes(self):
        (self.repo / "app.txt").write_text("slow capture\n")
        request = self.request()
        env = self.wrapper('if sys.argv[1:3] == ["ls-files", "--others"]: time.sleep(6)')
        result = self.helper("drain_capture_requests", env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(request.exists(), "valid capture was killed at the old five-second limit")
        self.assertEqual(len(list((self.queue / "inbox").glob("*.md"))), 1)

    def test_invalid_lock_fails_without_leaving_retry_intent(self):
        key = hashlib.sha256(str(self.repo.resolve()).encode()).hexdigest()
        lock = self.queue / "capture-locks" / key
        lock.mkdir(parents=True, mode=0o700)
        lock.chmod(0o777)
        result = self.cli("capture", "--project", str(self.repo))
        self.assertEqual(result.returncode, 1)
        self.assertIn("cannot lock", result.stderr)
        self.assertEqual(list((self.queue / "capture-requests").glob("*.json")), [])

    def test_replaced_checkout_request_leaves_active_replay(self):
        request = self.request()
        self.repo.rename(self.root / "original-repo")
        self.repo.mkdir()
        result = self.helper("drain_capture_requests")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(request.exists(), "permanently invalid intent still consumes replay slots")
        self.assertTrue(list((self.queue / "capture-requests/invalid").glob("*")))
        self.assertEqual(list((self.queue / "inbox").glob("*.md")), [])

    def test_invalid_retry_journal_does_not_block_other_queue_work(self):
        transactions = self.queue / ".retry-transactions"
        transactions.mkdir(mode=0o700)
        for index, content in enumerate((b"{broken", b"x" * 1804097, b"[]")):
            (transactions / ("retry-" + str(index) * 32 + ".json")).write_bytes(content)
        job = self.queue / "deferred/ready.md"
        job.write_text("---\nrepo: /fixture\nbranch: feature\neligible_after: 0\n---\n")
        result = self.helper("queue_lifecycle promote")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.queue / "inbox/ready.md").exists())
        self.assertEqual(list(transactions.glob("*.json")), [])
        self.assertEqual(len(list((transactions / "invalid").glob("*"))), 3)
        self.assertIn("quarantined", result.stderr)

    def test_transient_retry_storage_failure_keeps_recovery_journal(self):
        patch = self.queue / "diffs/failed.diff"
        patch.write_text("diff --git a/app.txt b/app.txt\n+retry\n")
        (self.queue / "failed/failed.md").write_text("---\nrepo: /fixture\nbranch: main\ndiff_file: " + str(patch) + "\ndiff_hash: " + hashlib.sha256(patch.read_bytes()).hexdigest() + "\n---\n")
        body = REDPEN.read_text().split("queue_lifecycle() {", 1)[1].split("<<'PYEOF'\n", 1)[1].split("\nPYEOF", 1)[0]
        # Fail the real inbox durability boundary after publication, then let
        # the unchanged helper finish the same transaction on the next run.
        injection = """import errno, os, sys
real_fsync = os.fsync
inbox_inode = os.stat(os.path.join(sys.argv[1], 'inbox')).st_ino
def fail_inbox_sync(fd):
    if os.fstat(fd).st_ino == inbox_inode:
        raise OSError(errno.ENOSPC, 'simulated full storage')
    return real_fsync(fd)
os.fsync = fail_inbox_sync
"""
        failed = subprocess.run([sys.executable, "-c", injection + body, str(self.queue), "retry", "failed.md"], capture_output=True, text=True)
        self.assertEqual(failed.returncode, 1)
        self.assertEqual(len(list((self.queue / ".retry-transactions").glob("*.json"))), 1)
        self.assertFalse((self.queue / ".retry-transactions/invalid").exists())
        recovered = self.helper("queue_lifecycle promote")
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assertEqual(list((self.queue / ".retry-transactions").glob("*.json")), [])
        self.assertEqual(len(list((self.queue / "inbox").glob("*.md"))), 1)

    def test_promotion_timestamp_survives_interruption_after_move(self):
        job = self.queue / "deferred/ready.md"
        job.write_text("---\nrepo: /fixture\nbranch: feature\neligible_after: 0\n---\n")
        os.utime(job, (time.time() - 3600,) * 2)
        hook = self.root / "interrupt"
        hook.write_text("#!/bin/sh\nkill -KILL \"$PPID\"\n")
        hook.chmod(0o700)
        started = time.time()
        result = self.helper("queue_lifecycle promote", env=dict(self.env, REDPEN_TEST_AFTER_QUEUE_PUBLICATION=str(hook)))
        self.assertNotEqual(result.returncode, 0)
        self.assertGreaterEqual((self.queue / "inbox/ready.md").stat().st_mtime, started)

    def test_invalid_base_branch_cannot_inject_frontmatter(self):
        self.config.write_text("REVIEW_BASE_BRANCH=$'main\\neligible_after: 0'\n")
        (self.repo / "app.txt").write_text("changed\n")
        result = self.cli("capture", "--project", str(self.repo))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Skipped", result.stdout)
        self.assertEqual(list((self.queue / "inbox").glob("*.md")), [])


if __name__ == "__main__":
    unittest.main()
