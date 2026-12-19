"""Synthetic hermetic root repositories for testing platform-bound mounts."""

def _fake_root_impl(ctx):
    ctx.symlink("/usr", "usr")
    ctx.file("etc/root_marker", ctx.attr.marker + "\n")
    ctx.file("root.digest", ctx.attr.digest + "\n")
    ctx.file("BUILD.bazel", 'exports_files(["root.digest"])\n')

fake_root = repository_rule(
    implementation = _fake_root_impl,
    attrs = {
        "marker": attr.string(mandatory = True),
        "digest": attr.string(mandatory = True),
    },
)

def _roots_ext_impl(_ctx):
    fake_root(name = "fake_root_a", marker = "root-A", digest = "digest-A")
    fake_root(name = "fake_root_b", marker = "root-B", digest = "digest-B")

roots_ext = module_extension(implementation = _roots_ext_impl)
