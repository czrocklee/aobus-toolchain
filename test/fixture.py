"""Run Bazel against an isolated consumer of the rules archive."""

import shutil
import subprocess


def prepare(work, name, archive_args, *flags, compiler, merge_output=False):
    subprocess.run(["bash", "test/prepare.sh", work, name, *archive_args], check=True)
    root = work / "root"

    def bazel(command, *args, cc=compiler, error=None):
        result = subprocess.run(
            [
                "bazel",
                "--batch",
                "--ignore_all_rc_files",
                f"--output_base={work}/base",
                command,
                "--lockfile_mode=error",
                f"--repo_env=CC={shutil.which(cc)}",
                "--repo_env=PATH",
                "--action_env=PATH",
                *flags,
                *args,
            ],
            cwd=root,
            check=False,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT if merge_output else subprocess.PIPE,
        )
        log = result.stdout if merge_output else result.stderr
        if error is None:
            assert result.returncode == 0, log
        else:
            assert result.returncode != 0 and error in log, log
        return result.stdout

    return root, bazel
