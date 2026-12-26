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
        file_check = """
test ! -L "$u/share/one"
test ! -L "$u/share/data"
""" if ctx.attr.is_test_rule else """
test -f "$u/share/one"
test -f "$u/share/data"
"""
        checks = """
rf="${{TEST_SRCDIR:-${{RUNFILES_DIR:-$0.runfiles}}}}"
u="$rf/_union/usr"
test ! -e "$rf/_union_layers"
{file_check}
test "$(readlink "$u/alias")" = share
test "$(cat "$u/alias/data")" = data
test -d "$u/empty"
test -z "$(ls -A "$u/empty")"
test "$(cat "$u/share/one")" = {mode}
test "$(cat "$u/share/two")" = {mode}
""".format(file_check = file_check, mode = mode)
    ctx.actions.write(script, "#!/bin/bash\nset -eu\n" + checks, is_executable = True)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles().merge_all(layers))]

union_test = rule(
    implementation = _union_test,
    test = True,
    attrs = {
        "collision": attr.string(),
        "ordinary": attr.bool(),
        "is_test_rule": attr.bool(default = True),
    },
)

union_binary = rule(
    implementation = _union_test,
    executable = True,
    attrs = {
        "collision": attr.string(),
        "ordinary": attr.bool(),
        "is_test_rule": attr.bool(default = False),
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

def _hardening_test_impl(ctx):
    script = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(
        script,
        """#!/bin/bash
set -eu
test -d /sys
test -z "$(ls -A /sys)"
if touch /sys/probe 2>/dev/null; then
    echo "/sys should be read-only" >&2
    exit 1
fi
test "$(readlink /dev/ptmx)" = pts/ptmx
python3 -c 'import os, pty; m, s = pty.openpty(); os.write(s, b"hi"); assert os.read(m, 2) == b"hi"; os.close(m); os.close(s)'
""",
        is_executable = True,
    )
    return [DefaultInfo(executable = script)]

hardening_test = rule(implementation = _hardening_test_impl, test = True)

def _empty_union_binary_impl(ctx):
    tree = ctx.actions.declare_directory(ctx.label.name + "_tree")
    ctx.actions.run_shell(
        outputs = [tree],
        arguments = [tree.path],
        command = """mkdir -p "$1" """,
        mnemonic = "MakeEmptyTree",
    )
    script = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(script, "#!/bin/bash\ntest -d \"$0.runfiles/_union/usr/share\"\n", is_executable = True)
    return [DefaultInfo(
        executable = script,
        runfiles = ctx.runfiles(root_symlinks = {"_union_layers/empty/usr/share": tree}),
    )]

empty_union_binary = rule(
    implementation = _empty_union_binary_impl,
    doc = "A tool whose union has no file, only a directory.",
    executable = True,
)

def _union_action_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".out")
    args = ctx.actions.args()
    args.add(ctx.executable.tool)
    args.add(out)
    ctx.actions.run_shell(
        outputs = [out],
        tools = [ctx.attr.tool[DefaultInfo].files_to_run],
        arguments = [args],
        command = """
"$1" || { echo "the tool failed" >&2; ls -lR "$1.runfiles" >&2; exit 1; }
if touch "$1.runfiles/_union/usr/share/new" 2>/dev/null; then echo "the union is writable" >&2; exit 1; fi
echo "$1" > "$2"
""",
        execution_requirements = {"supports-path-mapping": "1"},
        mnemonic = "UnionAction",
    )
    return [DefaultInfo(files = depset([out]))]

union_action = rule(
    implementation = _union_action_impl,
    doc = "Runs a tool with a union, which must be read-only although the action can write next to it.",
    attrs = {"tool": attr.label(executable = True, cfg = "exec")},
)

def _symlinked_tree_impl(ctx):
    tree = ctx.actions.declare_directory(ctx.label.name + "_tree")
    ctx.actions.run_shell(
        outputs = [tree],
        arguments = [tree.path],
        command = """
set -eu
mkdir -p "$1/po" "$1/.agents/skills/tool" "$1/.claude" "$1/pad"
printf 'hello' > "$1/po/zh_Hans.po"
ln -s zh_Hans.po "$1/po/zh_CN.po"
printf 'decode' > "$1/.agents/skills/tool/decode.mjs"
ln -s ../.agents/skills "$1/.claude/skills"
for i in $(seq 1 40); do printf '%s' "$i" > "$1/pad/f$i.txt"; done
""",
        mnemonic = "MakeSymlinkedTree",
    )
    out = ctx.actions.declare_file(ctx.label.name + ".out")
    ctx.actions.run_shell(
        inputs = [tree],
        outputs = [out],
        arguments = [tree.path, out.path, ctx.var.get("salt", "1")],
        command = """
set -eu
test "$(cat "$1/po/zh_CN.po")" = "hello"
test "$(cat "$1/po/zh_Hans.po")" = "hello"
test "$(cat "$1/.claude/skills/tool/decode.mjs")" = "decode"
test "$(cat "$1/.agents/skills/tool/decode.mjs")" = "decode"
printf '%s' "$3" > "$2"
""",
        mnemonic = "ReadSymlinkedTree",
    )
    return [DefaultInfo(files = depset([out]))]

symlinked_tree = rule(
    implementation = _symlinked_tree_impl,
    doc = "Exercises prefetching a disk-cached TreeArtifact with internal file and directory symlinks.",
)

def _downloaded_file_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".bin")
    url = ctx.var.get("dl_url", "")
    urls = [u for u in url.split(",") if u] if url else ctx.attr.urls
    ctx.actions.download(
        output = out,
        url = urls,
        integrity = ctx.attr.integrity,
        sha256 = ctx.attr.sha256,
        is_executable = ctx.attr.is_executable,
        mnemonic = "TestDownload",
        progress_message = "Downloading %{label}",
    )
    if not ctx.attr.consume:
        return [DefaultInfo(files = depset([out]))]
    result = ctx.actions.declare_file(ctx.label.name + ".out")
    ctx.actions.run_shell(
        inputs = [out],
        outputs = [result],
        arguments = [out.path, result.path],
        command = 'test "$(cat "$1")" = "downloaded-payload" && cat "$1" > "$2"',
        mnemonic = "ConsumeDownload",
    )
    return [DefaultInfo(files = depset([result]))]

downloaded_file = rule(
    implementation = _downloaded_file_impl,
    doc = "Exercises ctx.actions.download directly or consumed by a downstream action.",
    attrs = {
        "urls": attr.string_list(),
        "integrity": attr.string(),
        "sha256": attr.string(),
        "is_executable": attr.bool(),
        "consume": attr.bool(),
    },
)

def _installation_test(ctx):
    tree = ctx.actions.declare_directory(ctx.label.name + ".tree")
    index = ctx.actions.declare_file(tree.basename + ".union-metadata-v1")
    ctx.actions.run_shell(
        outputs = [tree, index],
        execution_requirements = {"requires-union-metadata": "1", "no-remote-exec": "1"},
        arguments = [tree.path],
        command = """set -eu
mkdir -p "$1"
echo ok > "$1/root_marker"
mkdir -p "$1/dir/empty"
echo plain > "$1/dir/data"
echo hello > "$1/tool"
echo script > "$1/script"
ln -s dir "$1/dirlink"
chmod 755 "$1/tool"
ln -s tool "$1/alias"
""",
    )
    directory = "etc" if ctx.attr.shadow else "etc/share/fixture"
    script = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.write(script, """#!/bin/bash
set -eu
u="$TEST_SRCDIR/_union"
test ! -e "$u/.union-metadata"
test -L /bin && test -L /lib && test -L /sbin
cd "$u/etc/share/fixture"
test -x tool
test ! -x root_marker
test -x script
test -d dir/empty
test "$(readlink dirlink)" = dir
test "$(cat dirlink/data)" = plain
test "$(readlink alias)" = tool
test "$(cat alias)" = hello
""", is_executable = True)
    return [DefaultInfo(executable = script, runfiles = ctx.runfiles(root_symlinks = {
        "_union_layers/files/" + directory: tree,
        "_union_layers/overrides/.union-metadata/test/executable/" + directory + "/script": index,
        "_union_layers/metadata/.union-metadata/test/tree/" + directory: index,
    }))]

installation_test = rule(implementation = _installation_test, test = True, attrs = {"shadow": attr.bool()})
