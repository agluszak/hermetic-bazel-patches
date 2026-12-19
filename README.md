# bazel-patches

Custom Linux build of [Bazel](https://github.com/bazelbuild/bazel): upstream Bazel
(tag in `bazel-tag.txt`, commit in `bazel-commit.txt`) plus the ordered patches in `patches/`.

## Patches

- `patches/0001-runfiles-union.patch` — Adds `--experimental_runfiles_union`, which projects
  `root_symlinks` under `_union_layers/<id>/<path>` into a merged `_union/<path>` tree during
  `RunfilesArtifactValue` construction. Enforces hard build-time errors on duplicate paths,
  shadowed layer entries, and file/directory/symlink prefix conflicts; preserves declared symlinks;
  and feeds the same execution mapping to both local hermetic sandboxes (`HardlinkedSandboxedSpawn`)
  and remote execution (`MerkleTreeComputer`).
- `patches/0002-platform-hermetic-root.patch` — Lets an execution `platform()` drive local hermetic
  sandbox mounts and verify the on-disk root digest via `exec_properties`
  (`sandbox.hermetic_root_repo`, `sandbox.hermetic_root_digest` or `container-image`'s
  `@sha256:<digest>`, optional `sandbox.hermetic_root_digest_file` and `sandbox.hermetic_mounts`).
  `PlatformUtils` strips `sandbox.*` keys from the REAPI `Platform` proto while `PlatformInfo`
  keeps them in local action keys, binding the mounted filesystem to every action key including
  actions with explicit environments.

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
- Merged tree artifacts, empty directories, regular files, and declared symlinks under the
  hermetic Linux sandbox
- Build-time failure on tree, file, symlink-prefix, and shadowed-layer conflicts
- Platform-driven hermetic root mounts (no CLI `/usr`/`/etc` mount flags), digest mismatch
  rejection, explicit-environment action cache invalidation when the platform digest changes, and
  `container-image` `@sha256:` digest extraction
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
