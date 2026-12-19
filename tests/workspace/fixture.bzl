"""A test executable whose runfiles include independent installed directories."""

def _union_test(ctx):
    kind = ctx.attr.collision
    mode = "remote" if ctx.var.get("producer") == "remote" else "local"
    layers = []
    for name in ["one", "two"]:
        tree = ctx.actions.declare_directory(ctx.label.name + "_" + name)
        ctx.actions.run_shell(
            outputs = [tree],
            arguments = [tree.path, name, mode],
            command = """mkdir -p "$1" && printf %s "$3" > "$1/$2" """,
            mnemonic = "MakeTree",
        )
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/" + name + "/usr/share": tree}))

    for empty_name, dest in [("empty_a", "usr/empty"), ("empty_b", "usr/empty"), ("empty_share", "usr/share")]:
        empty_tree = ctx.actions.declare_directory(ctx.label.name + "_" + empty_name)
        ctx.actions.run_shell(
            outputs = [empty_tree],
            arguments = [empty_tree.path],
            command = """mkdir -p "$1" """,
            mnemonic = "MakeEmptyTree",
        )
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/" + empty_name + "/" + dest: empty_tree}))

    file = ctx.actions.declare_file(ctx.label.name + ".txt")
    ctx.actions.write(file, "data")
    layers.append(ctx.runfiles(root_symlinks = {"_union_layers/files/usr/share/data": file}))
    link = ctx.actions.declare_symlink(ctx.label.name + ".link")
    ctx.actions.symlink(output = link, target_path = "share")
    layers.append(ctx.runfiles(root_symlinks = {"_union_layers/links/usr/alias": link}))

    if kind == "tree":
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/extra/usr/share": tree}))
    elif kind == "symlink":
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/extra/usr/alias/child": file}))
    elif kind == "file":
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/extra/usr/share/data": file}))
    elif kind == "layer":
        layers.append(ctx.runfiles(root_symlinks = {"_union_layers/files/usr/share/data": link}))

    script = ctx.actions.declare_file(ctx.label.name)
    if ctx.attr.ordinary:
        checks = """
test -f "$TEST_SRCDIR/_union_layers/one/usr/share/one"
test ! -e "$TEST_SRCDIR/_union"
"""
    else:
        checks = """
u="$TEST_SRCDIR/_union/usr"
test ! -e "$TEST_SRCDIR/_union_layers"
test ! -L "$u/share/one"
test ! -L "$u/share/data"
test "$(readlink "$u/alias")" = share
test "$(cat "$u/alias/data")" = data
test -d "$u/empty"
test -z "$(ls -A "$u/empty")"
test "$(cat "$u/share/one")" = {mode}
test "$(cat "$u/share/two")" = {mode}
""".format(mode = mode)
    ctx.actions.write(script, "#!/bin/bash\nset -eu\n" + checks, is_executable = True)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles().merge_all(layers))]

union_test = rule(
    implementation = _union_test,
    test = True,
    attrs = {
        "collision": attr.string(),
        "ordinary": attr.bool(),
    },
)

def _marker_reader_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".out")
    ctx.actions.run_shell(
        outputs = [out],
        arguments = [out.path],
        env = {"ONLY": "1"},
        command = '/usr/bin/cat /etc/root_marker > "$1"',
        mnemonic = "ReadRootMarker",
    )
    return [DefaultInfo(files = depset([out]))]

marker_reader = rule(implementation = _marker_reader_impl)

def repo_name(label):
    return Label(label).repo_name
