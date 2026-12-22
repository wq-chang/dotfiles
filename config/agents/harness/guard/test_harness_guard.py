#!/usr/bin/env -S python3 -I
"""Fixture-based tests for harness-guard.py.

Run:  python3 -I config/agents/harness/guard/test_harness_guard.py [-v]

Stdlib only (unittest), Python 3.9+ — same floor as the guard. The guard is
run with the same interpreter as the tests (sys.executable), so running this
file under an old python3 also checks the guard on that version.

Isolation, per test:
  - its own tempfile.TemporaryDirectory (honours TMPDIR; raises instead of
    returning an empty path, removed afterwards) holding the fixture repos
    and a private XDG_DATA_HOME, so nothing touches the real
    ~/.local/share or the caller's cwd/repo;
  - git runs with GIT_CONFIG_GLOBAL=/dev/null, GIT_CONFIG_NOSYSTEM=1 and a
    fixed author/committer, so the user's git config (gpg signing, hooks,
    templates) can't affect or break fixture commits;
  - any failing setup step raises, failing that test loudly.

Mtimes are set explicitly with os.utime instead of sleeping, so ordering
("source newer than stamp") is deterministic and the suite runs in seconds.
"""

from __future__ import annotations

import os
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
GUARD = os.path.join(HERE, "harness-guard.py")

PAST = 1577836800  # 2020-01-01T00:00:00Z
FUTURE = 2145916800  # 2038-01-01T00:00:00Z

GIT_ENV = {
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_AUTHOR_NAME": "test",
    "GIT_AUTHOR_EMAIL": "test@test",
    "GIT_COMMITTER_NAME": "test",
    "GIT_COMMITTER_EMAIL": "test@test",
}


class GuardTestCase(unittest.TestCase):
    """Per-test temp root with a private XDG_DATA_HOME and fixture repos."""

    tmp: str = ""
    xdg: str = ""
    env: dict[str, str] = {}  # noqa: RUF012 - replaced per instance in setUp
    _repo_count: int = 0

    def setUp(self) -> None:  # pyright: ignore[reportImplicitOverride]
        tmp = tempfile.TemporaryDirectory(prefix="harness-guard-test.")
        self.addCleanup(tmp.cleanup)
        # realpath: the guard canonicalises the repo root (macOS /tmp →
        # /private/tmp), and the XDG key is derived from that path.
        self.tmp = os.path.realpath(tmp.name)
        self.xdg = os.path.join(self.tmp, "xdg")
        os.mkdir(self.xdg)
        self.env = dict(os.environ)
        self.env.update(GIT_ENV)
        self.env["XDG_DATA_HOME"] = self.xdg
        self._repo_count = 0

    # --- fixtures ------------------------------------------------------------

    def git(self, repo: str, *args: str) -> None:
        _ = subprocess.run(
            ["git", "-C", repo, *args],
            env=self.env,
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )

    def make_repo(self, name: str | None = None) -> str:
        """Fresh repo with one committed app.ts. `name` may contain spaces."""
        self._repo_count += 1
        parent = os.path.join(self.tmp, f"repo{self._repo_count}")
        repo = os.path.join(parent, name) if name else parent
        os.makedirs(repo)
        self.git(repo, "init", "-q")
        _ = self.write(repo, "app.ts", "console.log('x')\n")
        self.git(repo, "add", "app.ts")
        self.git(repo, "commit", "-qm", "init")
        toplevel = subprocess.run(
            ["git", "-C", repo, "rev-parse", "--show-toplevel"],
            env=self.env,
            check=True,
            stdout=subprocess.PIPE,
            text=True,
        ).stdout.strip()
        # Refuse to continue if the fixture somehow isn't its own repo root
        # (e.g. nested in another checkout) — the guard would act on the wrong
        # project.
        self.assertEqual(os.path.realpath(toplevel), repo, "fixture repo root")
        return repo

    @staticmethod
    def write(repo: str, rel: str, text: str, mode: str = "w") -> str:
        path = os.path.join(repo, rel)
        with open(path, mode, encoding="utf-8") as fh:
            _ = fh.write(text)
        return path

    def project_dir(self, repo: str) -> str:
        return os.path.join(self.xdg, "agent-artifacts", repo.lstrip("/"), "harness")

    def feature_dir(self, repo: str) -> str:
        return os.path.join(self.project_dir(repo), "runs", "feat-x")

    def log_path(self, repo: str) -> str:
        return os.path.join(self.feature_dir(repo), "sensor-log.md")

    def state_path(self, repo: str) -> str:
        return os.path.join(self.project_dir(repo), ".guard-state")

    def active_path(self, repo: str) -> str:
        return os.path.join(self.project_dir(repo), "active")

    def arm(
        self,
        repo: str,
        log: str | None = "# sensor log\n",
        log_mtime: int | None = PAST,
    ) -> None:
        """Point the active marker at runs/feat-x; optionally seed the log."""
        feature = self.feature_dir(repo)
        os.makedirs(feature)
        if log is not None:
            path = self.log_path(repo)
            with open(path, "w", encoding="utf-8") as fh:
                _ = fh.write(log)
            if log_mtime is not None:
                os.utime(path, (log_mtime, log_mtime))
        with open(self.active_path(repo), "w", encoding="utf-8") as fh:
            _ = fh.write(feature + "\n")

    def seed_state(self, repo: str, content: str = "123 2\n") -> None:
        os.makedirs(self.project_dir(repo), exist_ok=True)
        with open(self.state_path(repo), "w", encoding="utf-8") as fh:
            _ = fh.write(content)

    def stamp_into_log(self, repo: str) -> int:
        """Append `--stamp` output to the log, like the implementer does."""
        proc = self.guard(repo, "--stamp")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        with open(self.log_path(repo), "a", encoding="utf-8") as fh:
            _ = fh.write(proc.stdout)
        return int(proc.stdout.split()[1])

    def commit_change(self, repo: str) -> None:
        _ = self.write(repo, "app.ts", "// change\n", mode="a")
        self.git(repo, "add", "app.ts")
        self.git(repo, "commit", "-qm", "change")

    @staticmethod
    def set_mtime(path: str, t: int) -> None:
        os.utime(path, (t, t))

    def make_git_shim(self) -> tuple[str, str]:
        """PATH dir with a git wrapper that logs its argv; returns (bin, log)."""
        real = shutil.which("git", path=self.env.get("PATH"))
        self.assertIsNotNone(real, "git not found on PATH")
        bindir = os.path.join(self.tmp, "shim-bin")
        os.mkdir(bindir)
        trace = os.path.join(bindir, "git.log")
        shim = os.path.join(bindir, "git")
        with open(shim, "w", encoding="utf-8") as fh:
            _ = fh.write(
                f'#!/bin/sh\nprintf \'%s\\n\' "$*" >>"{trace}"\nexec "{real}" "$@"\n'
            )
        os.chmod(shim, os.stat(shim).st_mode | stat.S_IXUSR)
        return bindir, trace

    # --- running the guard -----------------------------------------------------

    def guard(
        self,
        repo: str,
        *args: str,
        stdin: str | None = None,
        extra_env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        env = dict(self.env)
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            [sys.executable, "-I", GUARD, *args],
            cwd=repo,
            env=env,
            input=stdin if stdin is not None else "",
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )

    def assert_exit(
        self, proc: subprocess.CompletedProcess[str], code: int, what: str
    ) -> None:
        self.assertEqual(
            proc.returncode,
            code,
            (
                f"{what}: expected exit {code}, got {proc.returncode}\n"
                + f"stdout:\n{proc.stdout}\nstderr:\n{proc.stderr}"
            ),
        )


class TestGuard(GuardTestCase):
    # 1
    def test_01_no_active_marker_exits_0_and_clears_state(self) -> None:
        repo = self.make_repo()
        self.seed_state(repo)
        self.assert_exit(self.guard(repo), 0, "no active marker")
        self.assertFalse(
            os.path.exists(self.state_path(repo)), "stale guard state removed"
        )

    # 2
    def test_02_fresh_log_legacy_mtime_exits_0(self) -> None:
        repo = self.make_repo()
        self.arm(repo, log_mtime=FUTURE)
        self.assert_exit(self.guard(repo), 0, "fresh log")

    # 3
    def test_03_source_newer_than_log_exits_1_with_message(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.commit_change(repo)
        proc = self.guard(repo)
        self.assert_exit(proc, 1, "stale")
        self.assertIn("SENSOR GATE", proc.stdout)

    # 4
    def test_04_missing_log_exits_1(self) -> None:
        repo = self.make_repo()
        self.arm(repo, log=None)
        self.assert_exit(self.guard(repo), 1, "missing log")

    # 5
    def test_05_claude_mode_stale_exits_2_on_stderr(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.commit_change(repo)
        proc = self.guard(repo, "--claude", stdin='{"stop_hook_active":false}')
        self.assert_exit(proc, 2, "claude stale")
        self.assertIn("SENSOR GATE", proc.stderr)
        self.assertEqual(proc.stdout, "", "claude mode keeps stdout clean")

    # 5b
    def test_05b_claude_ignores_stop_hook_active(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        proc = self.guard(repo, "--claude", stdin='{"stop_hook_active":true}')
        self.assert_exit(proc, 2, "claude first block despite stop_hook_active")

    # 5c
    def test_05c_claude_drains_stdin_on_early_exit(self) -> None:
        repo = self.make_repo()  # no active marker → earliest exit path
        payload = b"\0" * (256 * 1024)  # > pipe buffer: an unread pipe → EPIPE
        proc = subprocess.Popen(
            [sys.executable, "-I", GUARD, "--claude"],
            cwd=repo,
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        writer_error: list[BaseException] = []

        def feed() -> None:
            assert proc.stdin is not None
            try:
                _ = proc.stdin.write(payload)
                proc.stdin.close()
            except (BrokenPipeError, OSError) as exc:
                writer_error.append(exc)

        thread = threading.Thread(target=feed)
        thread.start()
        code = proc.wait(timeout=30)
        thread.join(timeout=30)
        self.assertEqual(code, 0, "claude no-active exits 0")
        self.assertEqual(
            writer_error, [], "guard drained stdin (writer saw no broken pipe)"
        )

    # 6
    def test_06_loop_prevention_allows_third_block(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.assert_exit(self.guard(repo), 1, "block 1")
        self.assert_exit(self.guard(repo), 1, "block 2")
        self.assert_exit(self.guard(repo), 0, "block 3 allows stop")

    # 7
    def test_07_state_resets_when_log_fresh_again(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.assert_exit(self.guard(repo), 1, "initial block")
        self.set_mtime(self.log_path(repo), FUTURE)
        self.assert_exit(self.guard(repo), 0, "fresh log after block")
        self.assertFalse(
            os.path.exists(self.state_path(repo)), "fresh log removes guard state"
        )

    # 8
    def test_08_untracked_newer_file_is_a_source_change(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        _ = self.write(repo, "new-file.ts", "console.log('new')\n")  # untracked
        self.assert_exit(self.guard(repo), 1, "untracked newer file")

    # 9
    def test_09_stamped_log_passes_despite_old_log_mtime(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        _ = self.stamp_into_log(repo)
        self.set_mtime(self.log_path(repo), PAST)  # mtime stale, content fresh
        self.assert_exit(self.guard(repo), 0, "stamped log with old mtime")

    # 9b
    def test_09b_garbage_stamp_falls_back_to_mtime_and_is_stale(self) -> None:
        repo = self.make_repo()
        self.arm(repo, log="# sensor log\nSRC-FT <mtime>\n", log_mtime=PAST)
        self.assert_exit(self.guard(repo), 1, "garbage stamp (legacy fallback)")

    # 9c
    def test_09c_garbage_stamp_with_fresh_mtime_passes(self) -> None:
        repo = self.make_repo()
        self.arm(repo, log="# sensor log\nSRC-FT <mtime>\n", log_mtime=FUTURE)
        self.assert_exit(self.guard(repo), 0, "garbage stamp + fresh mtime")

    # 10
    def test_10_source_newer_than_stamp_is_stale(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        stamp = self.stamp_into_log(repo)
        path = self.write(repo, "app.ts", "// change\n", mode="a")
        self.set_mtime(path, stamp + 5)
        self.assert_exit(self.guard(repo), 1, "source newer than stamp")

    # 11
    def test_11_stamp_prints_fingerprint_line(self) -> None:
        repo = self.make_repo()
        proc = self.guard(repo, "--stamp")
        self.assert_exit(proc, 0, "--stamp")
        self.assertRegex(proc.stdout, r"\ASRC-FT [0-9]+\n\Z")

    # 12
    def test_12_abandon_disarms_and_clears_state(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.seed_state(repo, "123 1\n")
        self.assert_exit(self.guard(repo, "--abandon"), 0, "--abandon")
        self.assertFalse(
            os.path.exists(self.active_path(repo)), "--abandon removes active marker"
        )
        self.assertFalse(
            os.path.exists(self.state_path(repo)), "--abandon removes guard state"
        )
        self.assert_exit(self.guard(repo), 0, "guard passes after --abandon")

    # 13
    def test_13_vanished_feature_dir_disarms(self) -> None:
        repo = self.make_repo()
        self.seed_state(repo)
        with open(self.active_path(repo), "w", encoding="utf-8") as fh:
            _ = fh.write(os.path.join(self.project_dir(repo), "runs", "gone") + "\n")
        self.assert_exit(self.guard(repo), 0, "missing feature dir")
        self.assertFalse(
            os.path.exists(self.active_path(repo)), "removes active marker"
        )
        self.assertFalse(os.path.exists(self.state_path(repo)), "removes guard state")

    # 14
    def test_14_block_counter_resets_on_source_change(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        self.assert_exit(self.guard(repo), 1, "block 1")
        self.assert_exit(self.guard(repo), 1, "block 2")
        # New source mtime (beyond anything seen) → counter resets to block 1.
        path = self.write(repo, "app.ts", "// change\n", mode="a")
        self.set_mtime(path, os.stat(path).st_mtime_ns // 1_000_000_000 + 5)
        self.assert_exit(self.guard(repo), 1, "after source change (block 1 again)")
        self.assert_exit(self.guard(repo), 1, "block 2 again")
        self.assert_exit(self.guard(repo), 0, "block 3 allows stop")

    # 15
    def test_15_repo_path_with_spaces(self) -> None:
        repo = self.make_repo("my project")
        self.arm(repo)
        self.commit_change(repo)
        proc = self.guard(repo)
        self.assert_exit(proc, 1, "space-in-path stale")
        self.assertIn("SENSOR GATE", proc.stdout)

    # 16
    def test_16_empty_repo_exits_0_and_clears_state(self) -> None:
        repo = self.make_repo()
        self.git(repo, "rm", "-q", "app.ts")
        self.git(repo, "commit", "-qm", "empty")
        self.arm(repo, log="# log\n", log_mtime=None)
        self.seed_state(repo)
        self.assert_exit(self.guard(repo), 0, "empty repo")
        self.assertFalse(
            os.path.exists(self.state_path(repo)), "empty repo clears guard state"
        )

    # 17
    def test_17_fast_path_skips_source_walk(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        # mtime >= commit time, content unchanged → stamp >= commit, clean tree.
        self.set_mtime(os.path.join(repo, "app.ts"), FUTURE)
        _ = self.stamp_into_log(repo)
        self.seed_state(repo)
        bindir, trace = self.make_git_shim()
        proc = self.guard(
            repo, extra_env={"PATH": bindir + os.pathsep + self.env.get("PATH", "")}
        )
        self.assert_exit(proc, 0, "fast-path (stamp fresh + clean tree)")
        with open(trace, encoding="utf-8") as fh:
            calls = fh.read()
        self.assertIn("status", calls, "shim saw the guard's git calls")
        self.assertNotIn("ls-files", calls, "fast path skips the source walk")
        self.assertFalse(
            os.path.exists(self.state_path(repo)), "fast path clears guard state"
        )

    # 18
    def test_18_dirty_tree_defeats_fast_path(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        stamp = self.stamp_into_log(repo)
        dirty = self.write(repo, "dirty.ts", "// new\n")  # untracked
        self.set_mtime(dirty, stamp + 5)
        bindir, trace = self.make_git_shim()
        proc = self.guard(
            repo, extra_env={"PATH": bindir + os.pathsep + self.env.get("PATH", "")}
        )
        self.assert_exit(proc, 1, "fast path skipped (dirty tree)")
        with open(trace, encoding="utf-8") as fh:
            self.assertIn("ls-files", fh.read(), "dirty tree runs the source walk")

    # 19
    def test_19_active_run_is_scoped_to_its_project(self) -> None:
        armed = self.make_repo()
        other = self.make_repo()
        self.arm(armed)
        self.assert_exit(
            self.guard(other), 0, "active run in another project is ignored"
        )

    # 20
    def test_20_remediation_message_contents(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        proc = self.guard(repo)
        self.assert_exit(proc, 1, "stale")
        self.assertIn("harness.yaml", proc.stdout)
        self.assertIn(
            f'python3 -I "{GUARD}" --stamp', proc.stdout, "absolute guard path"
        )
        self.assertIn(
            "Failing results count too",
            proc.stdout,
            "blocked checkpoints may be logged",
        )

    # 21
    def test_21_failing_but_stamped_checkpoint_allows_stop(self) -> None:
        repo = self.make_repo()
        self.arm(repo)
        _ = self.write(
            repo, "app.ts", "// wip\n", mode="a"
        )  # dirty, newer than the log
        with open(self.log_path(repo), "a", encoding="utf-8") as fh:
            _ = fh.write("task 3: test → exit 1 (blocked: needs human decision)\n")
        _ = self.stamp_into_log(repo)
        self.assert_exit(self.guard(repo), 0, "failing-but-stamped checkpoint")

    # 22
    def test_22_symlink_counts_by_own_mtime(self) -> None:
        # lstat, not stat: a tracked symlink's target changing (here outside
        # the repo) must not make the run stale.
        repo = self.make_repo()
        outside = os.path.join(self.tmp, "outside")
        os.mkdir(outside)
        target = os.path.join(outside, "target.txt")
        with open(target, "w", encoding="utf-8") as fh:
            _ = fh.write("external\n")
        os.symlink(target, os.path.join(repo, "link.txt"))
        self.git(repo, "add", "link.txt")
        self.git(repo, "commit", "-qm", "link")
        self.arm(repo)
        # Old untracked file: a dirty tree defeats the fast path, so the
        # file walk (where lstat matters) actually runs.
        self.set_mtime(self.write(repo, "untracked.txt", "scratch\n"), PAST)
        _ = self.stamp_into_log(repo)
        self.set_mtime(target, FUTURE)  # only the symlink's target changes
        self.assert_exit(self.guard(repo), 0, "symlink target mtime ignored")


if __name__ == "__main__":
    _ = unittest.main()
