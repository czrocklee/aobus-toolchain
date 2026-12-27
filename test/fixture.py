"""Run Bazel against an isolated consumer of the rules."""

import shutil
import signal
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from pathlib import Path


def bazel_command(work):
    return [
        "bazel",
        "--ignore_all_rc_files",
        "--max_idle_secs=60",
        f"--output_base={(work / 'base').as_posix()}",
    ]


def _terminate(signum, _frame):
    sys.exit(128 + signum)


def _shutdown(work):
    if not (work / "base").is_dir():
        return
    try:
        subprocess.run(
            [*bazel_command(work), "shutdown"], cwd=work / "root", check=True
        )
    except (OSError, subprocess.CalledProcessError) as error:
        print(f"Warning: Bazel shutdown failed: {error}", file=sys.stderr)


@contextmanager
def workspace():
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        previous = signal.signal(signal.SIGTERM, _terminate)
        try:
            yield work
        finally:
            signal.signal(signal.SIGTERM, previous)
            _shutdown(work)


def prepare(work, name, archive_args, *flags, compiler, merge_output=False):
    subprocess.run(["bash", "test/prepare.sh", work, name, *archive_args], check=True)
    root = work / "root"

    def bazel(command, *args, cc=compiler, error=None):
        with subprocess.Popen(
            [
                *bazel_command(work),
                command,
                "--lockfile_mode=error",
                f"--repo_env=CC={shutil.which(cc)}",
                "--repo_env=PATH",
                "--action_env=PATH",
                *flags,
                *args,
            ],
            cwd=root,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT if merge_output else subprocess.PIPE,
        ) as client:
            try:
                stdout, stderr = client.communicate()
            except (KeyboardInterrupt, SystemExit):
                # Killing the client alone leaves shutdown waiting for the server's build.
                client.send_signal(signal.SIGINT)
                client.communicate()
                raise
        log = stdout if merge_output else stderr
        if error is None:
            assert client.returncode == 0, log
        else:
            assert client.returncode != 0 and error in log, log
        return stdout

    return root, bazel
