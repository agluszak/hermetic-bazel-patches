#!/usr/bin/env bash
# Test the packaged server in a workspace unrelated to the Bazel source tree.
set -euo pipefail
binary=$(realpath "${1:?pass the path to the patched Bazel executable}")
here=$(dirname "$(realpath "$0")")
mkdir -p "$HOME/.cache"
work=$(mktemp -d "$HOME/.cache/bazel-union-test.XXXXXXXX")
http_pid=""
trap '[[ -n "$http_pid" ]] && kill "$http_pid" 2>/dev/null || true; chmod -R u+w "$work" 2>/dev/null || true; rm -rf "$work"' EXIT
cp -r "$here/workspace" "$work/"
cd "$work/workspace"
bazel=("$binary" --batch --ignore_all_rc_files --output_base="$work/output")
common=(--repo_contents_cache="$work/repo_cache" --repository_cache="$work/dl_cache")
sandbox=("${common[@]}" --experimental_use_hermetic_linux_sandbox --spawn_strategy=linux-sandbox
         --sandbox_add_mount_pair=/usr --sandbox_add_mount_pair=/usr/bin:/bin
         --sandbox_add_mount_pair=/usr/lib:/lib --sandbox_add_mount_pair=/etc
         --sandbox_add_mount_pair=/tmp --sandbox_tmpfs_path=/tmp)
if [[ -d /usr/lib64 ]]; then sandbox+=(--sandbox_add_mount_pair=/usr/lib64:/lib64); fi

"${bazel[@]}" test "${sandbox[@]}" --test_output=errors //:ordinary
"${bazel[@]}" test "${sandbox[@]}" --test_output=errors --experimental_runfiles_union //:merged
for paths in off strip; do
    "${bazel[@]}" build "${sandbox[@]}" --experimental_runfiles_union --experimental_output_paths=$paths \
        //:merged_action //:empty_action
done
grep '^bazel-out/cfg/' bazel-bin/merged_action.out
"${bazel[@]}" run "${sandbox[@]}" --experimental_runfiles_union --build_runfile_links //:merged_bin
"${bazel[@]}" run "${sandbox[@]}" --experimental_runfiles_union --nobuild_runfile_links //:merged_bin
if "${bazel[@]}" build "${sandbox[@]}" --experimental_runfiles_union --keep_going \
    //:conflict //:prefix //:duplicate //:shadowed > "$work/conflicts" 2>&1; then
    echo "Expected the invalid runfiles layouts to fail during build" >&2
    exit 1
fi
expect_failure() {
    grep -E "from target //:$1\\).*($2)" "$work/conflicts" || { cat "$work/conflicts"; exit 1; }
}
expect_failure conflict 'Duplicate union path'
expect_failure prefix 'Union prefix conflict'
expect_failure duplicate 'Duplicate union path'
expect_failure shadowed 'Duplicate union layer entry|Obscured union input'
if "${bazel[@]}" run "${sandbox[@]}" --experimental_runfiles_union --nobuild_runfile_links \
    //:conflict_bin > "$work/run_conflict" 2>&1; then
    echo "Expected bazel run on conflicting union to fail" >&2
    exit 1
fi
grep -F 'Duplicate union path' "$work/run_conflict" || { cat "$work/run_conflict"; exit 1; }

# Verify platform-driven hermetic root mounts (auto-fetched by ToolchainResolutionFunction with no
# manual fetch), digest verification, and explicit-environment action-key invalidation.
plat_sandbox=("${common[@]}" --experimental_use_hermetic_linux_sandbox --spawn_strategy=linux-sandbox
              --sandbox_add_mount_pair=/tmp --sandbox_tmpfs_path=/tmp)
"${bazel[@]}" build "${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root //:read_marker
test "$(cat bazel-bin/read_marker.out)" = "root-A"
if "${bazel[@]}" build "${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root_bad_digest \
    //:read_marker > "$work/bad_digest" 2>&1; then
    echo "Expected mismatched hermetic root digest to fail" >&2
    exit 1
fi
grep -F 'Hermetic root digest mismatch' "$work/bad_digest" || { cat "$work/bad_digest"; exit 1; }
# Another root must not return results of this one from the disk cache, whose key has no sandbox.* properties.
disk=("${plat_sandbox[@]}" --disk_cache="$work/disk")
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root //:read_marker
"${bazel[@]}" clean
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root //:read_marker 2>&1 | tee "$work/disk_hit"
grep -F '1 disk cache hit' "$work/disk_hit"

# Same-size corruption must trigger a rebuild, then allow an ordinary disk hit on the repair.
blob=$(find "$work/disk" -type f -path '*/cas/*' -size 7c -exec grep -lFx 'root-A' {} +)
test -f "$blob"
printf 'broken\n' > "$blob"
"${bazel[@]}" clean
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root //:read_marker
test "$(cat bazel-bin/read_marker.out)" = "root-A"
test "$(cat "$blob")" = "root-A"
"${bazel[@]}" clean
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root //:read_marker 2>&1 | tee "$work/repaired_hit"
grep -F '1 disk cache hit' "$work/repaired_hit"

"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root_b //:read_marker
test "$(cat bazel-bin/read_marker.out)" = "root-B" || { echo "Got the result of another root" >&2; exit 1; }
if "${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root_unkeyed \
    //:read_marker > "$work/unkeyed" 2>&1; then
    echo "Expected a root without a digest to fail before cache lookup" >&2
    exit 1
fi
grep -F 'requires a digest' "$work/unkeyed" || { cat "$work/unkeyed"; exit 1; }
installed=("${disk[@]}" --experimental_runfiles_union --extra_execution_platforms=//:exec_root --platforms=//:exec_root --host_platform=//:exec_root --test_output=errors)
"${bazel[@]}" test "${installed[@]}" //:installation
"${bazel[@]}" clean
"${bazel[@]}" test "${installed[@]}" --nocache_test_results //:installation 2>&1 | tee "$work/staging_hit"
grep -F 'disk cache hit' "$work/staging_hit"
if "${bazel[@]}" test "${installed[@]}" //:shadow_platform > "$work/overlap" 2>&1; then
    echo "Expected a platform collision to fail" >&2
    exit 1
fi
grep -F 'would shadow platform file' "$work/overlap" || { cat "$work/overlap"; exit 1; }

# Update the same platform label to root-B using container-image @sha256: digest extraction.
sed -i '/name = "exec_root"/,/^)/ {
    s|@fake_root_a//:BUILD.bazel|@fake_root_b//:BUILD.bazel|
    s|"sandbox.hermetic_root_digest": "digest-A"|"container-image": "docker://example.invalid/root@sha256:digest-B"|
}' BUILD.bazel
# Only the last platform (exec_root) changed; rebuild without clean to verify explicit-env invalidation.
"${bazel[@]}" build "${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root //:read_marker
test "$(cat bazel-bin/read_marker.out)" = "root-B"

root_a=$(echo "$work"/output/external/*fake_root_a)
test "$(readlink "$root_a/etc/dangling")" = ../missing
test "$(stat -c %a "$root_a/etc/root_marker")" = 640

# Verify disk-cached TreeArtifacts with internal file and directory symlinks prefetch cleanly into
# a hermetic sandbox without overwriting symlinks or failing concurrent modification checks.
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root //:symlinked_tree
"${bazel[@]}" clean
"${bazel[@]}" build "${disk[@]}" --extra_execution_platforms=//:exec_root --define=salt=2 //:symlinked_tree 2>&1 | tee "$work/symlink_hit"
grep -F '1 disk cache hit' "$work/symlink_hit"
test "$(readlink bazel-bin/symlinked_tree_tree/po/zh_CN.po)" = zh_Hans.po
test "$(readlink bazel-bin/symlinked_tree_tree/.claude/skills)" = ../.agents/skills

# Verify hermetic /sys empty tmpfs and private /dev/pts pseudoterminals.
"${bazel[@]}" test "${sandbox[@]}" --experimental_hermetic_sandbox_empty_sys \
    --sandbox_explicit_pseudoterminal --test_output=errors //:hardening

# Verify ctx.actions.download: mirror fallback, SRI + hex sha256, is_executable, action-cache
# key invariance across URL changes, offline --repository_cache hits after clean, and hash mismatch.
mkdir -p "$work/http_root"
printf 'downloaded-payload\n' > "$work/http_root/payload.bin"
python3 - "$work/http_root" "$work/http_port" <<'PY' &
import functools, http.server, sys
root, port_file = sys.argv[1], sys.argv[2]
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=root)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(port_file, "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
PY
http_pid=$!
for _ in {1..50}; do [[ -s "$work/http_port" ]] && break; sleep 0.1; done
http_port=$(cat "$work/http_port")
dl_flags=("${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root)

"${bazel[@]}" build "${dl_flags[@]}" \
    --define="dl_url=http://127.0.0.1:${http_port}/missing,http://127.0.0.1:${http_port}/payload.bin" \
    //:download_sri
test "$(cat bazel-bin/download_sri.bin)" = "downloaded-payload"

"${bazel[@]}" build "${dl_flags[@]}" \
    --define="dl_url=http://127.0.0.1:${http_port}/payload.bin" \
    //:download_consumed
test "$(cat bazel-bin/download_consumed.out)" = "downloaded-payload"
test -x bazel-bin/download_consumed.bin

if "${bazel[@]}" build "${dl_flags[@]}" \
    --define="dl_url=http://127.0.0.1:${http_port}/payload.bin" \
    //:download_bad_hash > "$work/bad_dl" 2>&1; then
    echo "Expected checksum mismatch in ctx.actions.download to fail" >&2
    exit 1
fi
grep -iE 'checksum|does not match' "$work/bad_dl" || { cat "$work/bad_dl"; exit 1; }

# Change both the execution platform and mirror, then check the action cache without the payload. Check
# offline repository_cache recovery after bazel clean as well.
kill "$http_pid" 2>/dev/null || true
wait "$http_pid" 2>/dev/null || true
http_pid=""

payload_sha256=bcb0fb9711afb9ff74436071cc438a16827f756857f5b8bd5aa383eaab517b0b
payload_sha512=$(printf 'downloaded-payload\n' | sha512sum | awk '{print $1}')
test -f "$work/dl_cache/content_addressable/sha256/$payload_sha256/file"
test -f "$work/dl_cache/content_addressable/sha512/$payload_sha512/file"
cp -a "$work/dl_cache" "$work/no_payload_cache"
rm -rf "$work/no_payload_cache/content_addressable/sha256/$payload_sha256" \
       "$work/no_payload_cache/content_addressable/sha512/$payload_sha512"

"${bazel[@]}" build "${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root_b \
    --repository_cache="$work/no_payload_cache" --repository_disable_download \
    --define="dl_url=http://127.0.0.1:1/dead" \
    //:download_sri 2>&1 | tee "$work/dl_action_cache_hit"
grep -F 'action cache hit' "$work/dl_action_cache_hit"

"${bazel[@]}" clean
"${bazel[@]}" build "${dl_flags[@]}" --repository_disable_download \
    --define="dl_url=http://127.0.0.1:1/dead" \
    //:download_sri //:download_consumed
test "$(cat bazel-bin/download_sri.bin)" = "downloaded-payload"
test "$(cat bazel-bin/download_consumed.out)" = "downloaded-payload"

"${bazel[@]}" clean
if "${bazel[@]}" build "${plat_sandbox[@]}" --extra_execution_platforms=//:exec_root \
    --repository_cache="$work/no_payload_cache" --repository_disable_download \
    --define="dl_url=http://127.0.0.1:1/dead" \
    //:download_sri > "$work/offline_miss" 2>&1; then
    echo "Expected offline cache miss to fail" >&2
    exit 1
fi
grep -F 'download is disabled' "$work/offline_miss" || { cat "$work/offline_miss"; exit 1; }

# Use the upstream self-test cluster with private loopback and no external executor.
case $(uname -m) in
    x86_64) sha=3385b09797af75c4e53d5a61c24662e909ffa8096e1942d781bd21e67095eda7 ;;
    aarch64) sha=d8a53a461f4d736515c6f1d990db3a6f91a4f59210177f310096701840822074 ;;
    *) exit 1 ;;
esac
curl -fsSL --retry 3 "https://github.com/TraceMachina/nativelink/releases/download/v1.10.3/nativelink-1.10.3-$(uname -m)-unknown-linux-musl.tar.gz" -o "$work/nl.tgz"
curl -fsSL --retry 3 https://raw.githubusercontent.com/TraceMachina/nativelink/v1.10.3/nativelink-config/examples/local_rbe_self_test.json5 -o "$work/config.json5"
echo "$sha  $work/nl.tgz" | sha256sum -c
echo "9c3b5180ee8a8352f9b6f8fee17e2e653d959a2372a28fde3f37a26872543cf1  $work/config.json5" | sha256sum -c
tar -xzf "$work/nl.tgz" -C "$work" nativelink
sed "s|/tmp/nativelink-local-rbe-test|$work/native|g; s|0[.]0[.]0[.]0|127.0.0.1|g" \
    "$work/config.json5" > "$work/serve.json5"
install=$("${bazel[@]}" info install_base)
"$install/linux-sandbox" -N -W "$work" -w "$install.lock" -- \
    /bin/bash "$here/remote.sh" "$work" "${bazel[@]}"
