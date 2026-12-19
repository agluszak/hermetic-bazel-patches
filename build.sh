#!/usr/bin/env bash
# Build the pinned source with exactly the patches in this repository.
set -euo pipefail
export LC_ALL=C
cd "$(dirname "$0")"
repo=$PWD
src=${BAZEL_SRC:-"$repo/../bazel"}
tag=$(<bazel-tag.txt)
commit=$(<bazel-commit.txt)
patches=("$repo"/patches/*.patch)

if [[ ! -e $src ]]; then
    git clone --depth 1 --branch "$tag" https://github.com/bazelbuild/bazel.git "$src"
fi
src=$(realpath "$src")
if [[ $(git -C "$src" rev-parse HEAD) != "$commit" ||
      $(git -C "$src" rev-parse "refs/tags/$tag^{commit}") != "$commit" ]]; then
    echo "Expected Bazel $tag ($commit) in $src" >&2
    exit 1
fi

# A temporary index lets us verify an already-patched checkout without staging
# anything or discarding work in the developer's checkout.
(
    cd "$src"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    export GIT_INDEX_FILE="$tmp/index"
    git read-tree HEAD
    git apply --cached --whitespace=error "${patches[@]}"
    if ! git diff --quiet; then
        if ! git diff --quiet HEAD; then
            echo "Checkout differs from both upstream and the patch series. Set BAZEL_SRC to a fresh path." >&2
            exit 1
        fi
        git apply --whitespace=error "${patches[@]}"
    fi
    git diff --exit-code
)

case $(uname -sm) in
    "Linux x86_64") arch=x86_64 ;;
    "Linux aarch64") arch=arm64 ;;
    *) echo "Expected Linux on x86_64 or aarch64" >&2; exit 1 ;;
esac
digest=$(cat "${patches[@]}" | sha256sum)
label="$tag-patched.${digest:0:12}"
name="bazel-$label-linux-$arch"
(
    cd "$src"
    bazelisk --nosystem_rc --nohome_rc --host_jvm_args=-Xmx5g build \
        --lockfile_mode=error --compilation_mode=opt --stamp "$@" \
        --embed_label="$label" //src:bazel
)
mkdir -p dist
install -m 755 "$src/bazel-bin/src/bazel" "dist/$name"
"dist/$name" --batch --ignore_all_rc_files version | grep -Fx "Build label: $label"
(cd dist && sha256sum "$name" > "$name.sha256")
echo "Built $repo/dist/$name"
if [[ -n ${GITHUB_OUTPUT:-} ]]; then
    echo "name=$name" >> "$GITHUB_OUTPUT"
fi
