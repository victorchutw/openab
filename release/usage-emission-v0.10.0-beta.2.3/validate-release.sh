#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$release_dir" rev-parse --show-toplevel)
metadata=${1:-"$release_dir/release.env"}

fail() {
  printf 'release validation failed: %s\n' "$*" >&2
  exit 1
}

test -f "$metadata" || fail "metadata file does not exist: $metadata"
# shellcheck disable=SC1090
source "$metadata"

expect() {
  local name=$1
  local expected=$2
  local actual=${!name-}
  test "$actual" = "$expected" \
    || fail "$name must be '$expected', got '$actual'"
}

expect RELEASE_BRANCH 'release/usage-emission-v0.10.0-beta.2'
expect RELEASE_TAG 'usage-emission-v0.10.0-beta.2.3'
expect SOURCE_BRANCH 'patch/usage-emission-v0.10.0-beta.2'
expect SOURCE_COMMIT 'c002be53146d0d271a4a199970e8d66ee34d6c5b'
expect SOURCE_PARENT '967270087ab74b32bcba9f6bc89a402e7abc3aca'
expect IMAGE 'ghcr.io/victorchutw/openab'
expect IMAGE_TAG '0.10.0-beta.2-codex-usage.3'
expect OPENAB_VERSION '0.10.0'
expect NPM_VERSION '12.0.1'
expect CODEX_ACP_VERSION '1.1.4'
expect CODEX_VERSION '0.144.1'
expect TRIVY_IMAGE 'ghcr.io/aquasecurity/trivy@sha256:bcc376de8d77cfe086a917230e818dc9f8528e3c852f7b1aff648949b6258d1c'

origin_url=$(git -C "$repo_root" remote get-url origin)
case "$origin_url" in
  https://github.com/victorchutw/openab | \
  https://github.com/victorchutw/openab.git | \
  git@github.com:victorchutw/openab.git)
    ;;
  *)
    fail "origin must be the victorchutw/openab fork, got '$origin_url'"
    ;;
esac

test "$(git -C "$repo_root" rev-parse "$SOURCE_COMMIT^")" = "$SOURCE_PARENT" \
  || fail "source parent does not match the upstream v0.10.0-beta.2 commit"
test "$(git -C "$repo_root" rev-list --count "$SOURCE_PARENT..$SOURCE_COMMIT")" = 1 \
  || fail "source patch must remain exactly one commit above the upstream release"
git -C "$repo_root" merge-base --is-ancestor "$SOURCE_COMMIT" HEAD \
  || fail "release branch must descend from the exact source commit"

while IFS= read -r changed_file; do
  case "$changed_file" in
    .github/workflows/validate-usage-emission-release.yml | \
    docs/custom-images/private-usage-emission-image.md | \
    release/usage-emission-v0.10.0-beta.2.3/*)
      ;;
    *)
      fail "release branch changes source or an unapproved path: $changed_file"
      ;;
  esac
done < <(git -C "$repo_root" diff --name-only "$SOURCE_COMMIT..HEAD")

if test "${CHECK_REMOTE:-0}" = 1; then
  remote_source=$(git -C "$repo_root" ls-remote origin "refs/heads/$SOURCE_BRANCH" | awk '{print $1}')
  test "$remote_source" = "$SOURCE_COMMIT" \
    || fail "remote source branch moved: expected $SOURCE_COMMIT, got ${remote_source:-missing}"
fi

if test -n "${GITHUB_REF_TYPE:-}"; then
  case "$GITHUB_REF_TYPE" in
    branch)
      test "${GITHUB_REF_NAME:-}" = "$RELEASE_BRANCH" \
        || fail "branch validation may only run on $RELEASE_BRANCH"
      ;;
    tag)
      test "${GITHUB_REF_NAME:-}" = "$RELEASE_TAG" \
        || fail "release publication may only run for $RELEASE_TAG"
      test "$(git -C "$repo_root" cat-file -t "refs/tags/$RELEASE_TAG")" = tag \
        || fail "$RELEASE_TAG must be an annotated Git tag"
      test "$(git -C "$repo_root" rev-list -n 1 "$RELEASE_TAG")" = "$(git -C "$repo_root" rev-parse HEAD)" \
        || fail "annotated release tag does not point at the checked-out release commit"
      ;;
    *)
      fail "unsupported GitHub ref type: $GITHUB_REF_TYPE"
      ;;
  esac
fi

if test -n "${GITHUB_OUTPUT:-}"; then
  {
    printf 'source_commit=%s\n' "$SOURCE_COMMIT"
    printf 'source_parent=%s\n' "$SOURCE_PARENT"
    printf 'image=%s\n' "$IMAGE"
    printf 'image_tag=%s\n' "$IMAGE_TAG"
    printf 'release_tag=%s\n' "$RELEASE_TAG"
    printf 'openab_version=%s\n' "$OPENAB_VERSION"
    printf 'npm_version=%s\n' "$NPM_VERSION"
    printf 'codex_acp_version=%s\n' "$CODEX_ACP_VERSION"
    printf 'codex_version=%s\n' "$CODEX_VERSION"
    printf 'trivy_image=%s\n' "$TRIVY_IMAGE"
  } >> "$GITHUB_OUTPUT"
fi

printf 'release metadata and lineage are valid\n'
