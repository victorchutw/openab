#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source_tree=${1:?usage: stage-build-context.sh SOURCE_TREE}

# shellcheck disable=SC1091
source "$release_dir/release.env"

test "$(git -C "$source_tree" rev-parse HEAD)" = "$SOURCE_COMMIT"
test "$(git -C "$source_tree" rev-parse HEAD^)" = "$SOURCE_PARENT"
test -z "$(git -C "$source_tree" status --porcelain)"

git -C "$source_tree" apply --check "$release_dir/Cargo.lock.patch"
git -C "$source_tree" apply "$release_dir/Cargo.lock.patch"
git -C "$source_tree" diff --unified=1 -- Cargo.lock \
  | cmp "$release_dir/Cargo.lock.patch" -

mkdir -p "$source_tree/.release"
cp "$release_dir/Dockerfile" "$source_tree/.release/Dockerfile"
cp "$release_dir/THIRD_PARTY_NOTICES.md" "$source_tree/.release/THIRD_PARTY_NOTICES.md"

printf 'staged release packaging and normalized lockfile around source commit %s\n' \
  "$SOURCE_COMMIT"
