"""Standard-library Python drivers for native application tests."""

load("@rules_shell//shell:sh_test.bzl", "sh_test")

def python_process_test(name, script, data = None, args = None, **kwargs):
    """Run a Python script in isolated mode with Bazel test runfiles.

    Args:
        name: Test target name.
        script: Label of one Python 3 script.
        data: Binaries and other runtime inputs.
        args: Script arguments, including $(rootpath ...) references to data.
        **kwargs: Other sh_test attributes.
    """
    sh_test(
        name = name,
        srcs = [Label("//rules/testing:python.sh")],
        args = ["$(rootpath %s)" % script] + (args or []),
        data = [script] + (data or []),
        **kwargs
    )
