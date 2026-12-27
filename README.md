# bazel-patches

Custom Linux build of [Bazel](https://github.com/bazelbuild/bazel): upstream Bazel
(tag in `bazel-tag.txt`, commit in `bazel-commit.txt`) plus the ordered patches in `patches/`.

## Patches

- `patches/0001-runfiles-union.patch` — Adds `--experimental_runfiles_union`, which projects
  `root_symlinks` under `_union_layers/<id>/<path>` into a merged `_union/<path>` tree during
  `RunfilesArtifactValue` construction and `bazel run` runfiles materialization. Enforces hard
  errors on duplicate paths, shadowed layer entries, and file/directory/symlink prefix conflicts;
  preserves declared symlinks and empty directories; and feeds the same execution mapping to local
  hermetic sandboxes (`HardlinkedSandboxedSpawn`), `bazel run` (`RunfilesTreeUpdater`), and remote
  execution (`MerkleTreeComputer`).
  Tools get the merged tree too. Two layers must not have the same path, even with equal contents. Links belong
  in layers as declared symlinks when they can dangle or cross package boundaries. For links inside a
  tree, see patch 0009.
- `patches/0002-platform-hermetic-root.patch` — Lets an execution `platform()` drive local hermetic
  sandbox mounts and verify the on-disk root digest via `exec_properties`
  (`sandbox.hermetic_root_repo`, `sandbox.hermetic_root_digest` or `container-image`'s
  `@sha256:<digest>`, optional `sandbox.hermetic_root_digest_file` and `sandbox.hermetic_mounts`).
  A root with no digest is rejected during platform selection, before a cache lookup can bypass
  the sandbox. The default mounts are `/usr` and optional `/etc`. The usual merged-/usr aliases
  are relative symlinks, so paths such as `/bin/sh` follow an overlay on `/usr`. Explicit mount
  lists define the complete layout themselves. The digest file asserts the repository's identity.
  Its author is responsible for making that identity cover everything mounted.
  `ToolchainResolutionFunction` auto-fetches `sandbox.hermetic_root_repo` through Skyframe for the
  selected execution platform so no bootstrap fetch is needed; `PlatformUtils` strips `sandbox.*` keys from the REAPI `Platform` proto while
  `PlatformInfo` keeps them in local action keys, binding the mounted filesystem to every action
  key including actions with explicit environments. `RemoteExecutionService` puts the digest and the
  mounts into the salt of the disk and remote cache keys, so another root never returns results of this one.
- `patches/0003-hermetic-sandbox-hardening.patch` — Hardens `linux-sandbox` in hermetic mode:
  mounts a private `devpts` (`/dev/pts` + `/dev/ptmx -> pts/ptmx`) when
  `--sandbox_explicit_pseudoterminal` is enabled, and adds `--experimental_hermetic_sandbox_empty_sys`
  to mount an empty read-only `tmpfs` at `/sys` instead of exposing host `sysfs`.
- `patches/0004-prune-unchanged-build-files.patch` — Backports
  [Bazel #31563](https://github.com/bazelbuild/bazel/pull/31563) to avoid reloading packages when
  sandbox hardlinks change the metadata of unchanged BUILD and Starlark files. Drop this patch
  when the pinned release includes the upstream fix.
- `patches/0005-repository-files.patch` — Lets repository rules create files exactly as a package has them, without
  programs of the host: `repository_ctx.symlink(target, link, resolve = False)` keeps a relative or dangling target,
  `chmod(path, mode)` ignores the umask, and `sha256(content)` returns the digest of a string.
- `patches/0006-prefetch-tree-symlinks.patch` — Resolves internal file and directory symlinks below
  a `TreeArtifact` root inside `AbstractActionInputPrefetcher` before keying downloads and writing
  materialized files. Without this, lazily prefetching a disk-cached `TreeArtifact` with internal
  symlinks overwrites symlinks on disk with regular files and races `setContentsProxy()` on shared
  metadata, triggering spurious `"input dependency ... was modified during execution"` failures in
  hermetic Linux sandboxes.
- `patches/0007-actions-download.patch` — Adds `ctx.actions.download(output, url, integrity=...,
  sha256=..., is_executable=..., canonical_id=..., headers=..., mnemonic=..., progress_message=...)`
  backed by Bazel's own `DownloadManager` and content-addressed `--repository_cache`. Exactly one
  checksum (`integrity` or `sha256`) is required and validated during analysis; the `DownloadAction`
  key depends only on `(integrity, is_executable, canonical_id)` — never on any tool executable,
  execution platform, or mirror URL — so cached downloads survive tool/crate rebuilds, `bazel clean`,
  offline builds (`--repository_disable_download`), and remote execution.
- `patches/0008-disk-cache-without-fsync.patch` avoids a journal flush for each disk cache write.
  A crash may lose recent entries. New action results carry a CRC32C over the action hash and the
  serialized result in an unknown protobuf field. Other Bazel clients can still read them. Existing
  plain results remain usable but lack this checksum. Bazel checks referenced file sizes at lookup
  and verifies content digests when it reads blobs, including directory trees. It buffers files up
  to 64 KiB and hashes larger files while copying them into staging. This costs CPU and forgoes
  reflinks on download. Large streams without a staging path get a separate verification pass so a
  remote retry can use the same stream. A digest mismatch evicts the blob and triggers the normal
  cache miss and repair path. These checks cover accidental corruption. Only share a writable cache
  with trusted clients.
- `patches/0009-runfiles-metadata.patch` preserves installed trees in the hermetic Linux sandbox.
  An action with `requires-union-metadata` and `no-remote-exec` declares a directory and an adjacent
  file named `<directory>.union-metadata-v1`. The sandbox writes the latter before Bazel normalizes
  outputs. Put the file at `.union-metadata/<layer>/tree/<destination>` inside the union alongside
  the directory at `<destination>`. Both are ordinary cached inputs. Staging restores internal
  links, empty directories and executable bits. Files under the corresponding `data` and
  `executable` prefixes mark individual paths, taking precedence over tree modes. A mode change
  uses a private copy. Staging rejects a union that would replace different platform contents.
  Only local hermetic spawns interpret this metadata. Use these layers for actions and tests,
  since the client of `bazel run` and remote workers only receive the ordinary runfiles mapping.

## Building locally

`./build.sh` clones (or validates an existing) upstream checkout in `../bazel` (override with
`BAZEL_SRC`), verifies the patch series applies cleanly, builds `//src:bazel`, embeds a version
label `<tag>-patched.<12-char-patch-sha256>`, and writes the binary and `.sha256` checksum into `dist/`:

```bash
./build.sh --jobs=8
```

For faster local iteration, pass `--compilation_mode=fastbuild` (CI builds with `--compilation_mode=opt`):

```bash
./build.sh --jobs=8 --compilation_mode=fastbuild
```

## Testing

`./tests/test.sh` exercises a built binary in a standalone workspace:

- Ordinary runfiles behavior with `--experimental_runfiles_union` disabled
- Merged tree artifacts, empty directories, regular files, and declared symlinks under both
  `bazel test` (hermetic Linux sandbox) and `bazel run` (`--build_runfile_links` and
  `--nobuild_runfile_links`)
- Read-only merged trees, also without any file, for tools of build actions with and without path mapping
- Build-time and `bazel run` failure on tree, file, symlink-prefix, and shadowed-layer conflicts
- Platform-driven hermetic root mounts (auto-fetched via Skyframe with no CLI `/usr`/`/etc` mount
  flags or manual `bazel fetch`), digest mismatch rejection, explicit-environment action cache
  invalidation when the platform digest changes, and `container-image` `@sha256:` digest extraction
- Relative dangling links, permissions and digests in repository rules
- Disk cache hits with the same root, recovery from same-size corruption, and misses when only
  `sandbox.hermetic_root_digest` changes
- Lazily prefetching a disk-cached `TreeArtifact` containing internal file and directory symlinks
  into a hermetic Linux sandbox without overwriting symlinks or triggering false concurrent
  modification failures
- `ctx.actions.download` with mirror fallback, SRI (`sha512-`) and hex `sha256` verification,
  `is_executable`, offline `--repository_cache` hits after `bazel clean` and server shutdown,
  action-key invariance across URL changes, checksum mismatch rejection, and RBE consumption under
  `--remote_download_minimal`
- Hermetic `--experimental_hermetic_sandbox_empty_sys` (empty read-only `/sys`) and
  `--sandbox_explicit_pseudoterminal` (working private `devpts` / `pty.openpty()`)
- Remote execution against a pinned local NativeLink worker inside a private network namespace
  using a platform with `sandbox.*` properties (verifying `PlatformUtils` strips them from REAPI),
  confirming remote execution of producers and test from the JSON execution log

```bash
./tests/test.sh dist/bazel-*-linux-x86_64
```

## Updating patches or Bazel version

1. Edit the checkout in `../bazel` (at the commit in `bazel-commit.txt`) and run Bazel's affected
   Java tests (`ActionsTests`, `ExecTests`, `merkletree`, `RunfilesTest`, `SmallTests`,
   `SpawnRunnerTests`).
2. Regenerate the patch:

   ```bash
   git -C ../bazel diff --binary -- src > patches/0001-runfiles-union.patch
   ```

3. To bump upstream Bazel, update `bazel-tag.txt` and `bazel-commit.txt`, update
   `bootstrap_sha256` in `.github/workflows/build.yml` if upstream's `.bazelversion` changed, and
   rebase `patches/`.

## Releasing

1. Push to GitHub and wait for the **Build** workflow (`.github/workflows/build.yml`) to pass on
   both `linux-x86_64` and `linux-arm64`.
2. Run the **Publish** workflow (`.github/workflows/publish.yml`) on the same commit to verify
   checksums and create the GitHub Release.
