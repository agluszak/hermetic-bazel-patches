"""Synthetic hermetic root repositories for testing platform-bound mounts."""

def _fake_root_impl(ctx):
    ctx.symlink("/usr", "usr")
    ctx.symlink(ctx.path("/usr/bin/awk").realpath, "etc/alternatives/awk")
    ctx.file("etc/root_marker", ctx.attr.marker + "\n")
    ctx.file("root.digest", ctx.attr.digest + "\n")
    ctx.symlink("../missing", "etc/dangling", resolve = False)
    ctx.chmod("etc/root_marker", 0o640)
    if ctx.sha256("abc") != "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad":
        fail("wrong digest")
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
