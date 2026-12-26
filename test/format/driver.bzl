"""Expose an executable with a second output and a runtime-only dependency."""

def _driver_impl(ctx):
    driver = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(driver, """#!/bin/sh
set -eu
if [ -n "${RUNFILES_DIR:-}" ] || [ -d "$0.runfiles" ]; then
    exec "${RUNFILES_DIR:-$0.runfiles}/_main/shell-tool" "$@"
fi
while read -r key path; do
    if [ "$key" = _main/shell-tool ]; then exec "$path" "$@"; fi
done < "$RUNFILES_MANIFEST_FILE"
exit 1
""", is_executable = True)
    extra = ctx.actions.declare_file(ctx.label.name + ".txt")
    ctx.actions.write(extra, "not an executable")
    return [DefaultInfo(
        executable = driver,
        files = depset([driver, extra]),
        runfiles = ctx.runfiles(files = [ctx.file.tool]),
    )]

shell_driver = rule(
    implementation = _driver_impl,
    executable = True,
    attrs = {"tool": attr.label(mandatory = True, allow_single_file = True)},
)
