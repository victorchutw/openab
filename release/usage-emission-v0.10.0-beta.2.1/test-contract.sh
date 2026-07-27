#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$release_dir" rev-parse --show-toplevel)
workflow="$repo_root/.github/workflows/publish-usage-emission-image.yml"
guide="$repo_root/docs/custom-images/private-usage-emission-image.md"
validator="$release_dir/validate-release.sh"
metadata="$release_dir/release.env"
dockerfile="$release_dir/Dockerfile"
lock_patch="$release_dir/Cargo.lock.patch"

fail() {
  printf 'release contract test failed: %s\n' "$*" >&2
  exit 1
}

test -x "$validator" || fail "validator is missing or not executable"
test -f "$metadata" || fail "release metadata is missing"
test -f "$workflow" || fail "release workflow is missing"
test -f "$guide" || fail "public installation guide is missing"

"$validator" "$metadata"

test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT

sed \
  's/c002be53146d0d271a4a199970e8d66ee34d6c5b/0000000000000000000000000000000000000000/' \
  "$metadata" > "$test_dir/bad-source.env"
if "$validator" "$test_dir/bad-source.env" >/dev/null 2>&1; then
  fail "validator accepted a changed source commit"
fi

sed \
  's#ghcr.io/victorchutw/openab#ghcr.io/example/openab#' \
  "$metadata" > "$test_dir/bad-image.env"
if "$validator" "$test_dir/bad-image.env" >/dev/null 2>&1; then
  fail "validator accepted a changed image name"
fi

if grep -En 'workflow_dispatch|pull_request' "$workflow"; then
  fail "workflow exposes a trigger other than the fixed branch and tag"
fi

while IFS= read -r action_ref; do
  [[ "$action_ref" =~ @[0-9a-f]{40}$ ]] \
    || fail "GitHub Action is not pinned by full commit SHA: $action_ref"
done < <(awk '/^[[:space:]]*uses:/ {print $2}' "$workflow")

test "$(grep -Fc 'fetch-depth: 2' "$workflow")" = 3 \
  || fail "each exact source checkout must fetch its fixed parent"
grep -F 'release/usage-emission-v0.10.0-beta.2' "$workflow" >/dev/null \
  || fail "workflow does not name the fixed release branch"
grep -F 'usage-emission-v0.10.0-beta.2.1' "$workflow" >/dev/null \
  || fail "workflow does not name the fixed annotated tag"
grep -F "github.ref_type == 'tag'" "$workflow" >/dev/null \
  || fail "publish job is not restricted to the release tag"
# The GitHub expression must remain literal in the workflow source.
# shellcheck disable=SC2016
grep -F 'candidate-${{ github.run_id }}-${{ github.run_attempt }}' "$workflow" >/dev/null \
  || fail "canonical build is not staged under a unique candidate tag"
grep -F 'Smoke-test and scan the published digest for both architectures' "$workflow" >/dev/null \
  || fail "published multi-architecture digest is not runtime-tested and scanned"
grep -F 'Promote the verified digest to the immutable release tag' "$workflow" >/dev/null \
  || fail "verified candidate digest is not promoted to the formal image tag"

scan_line=$(grep -nF 'Smoke-test and scan the published digest for both architectures' "$workflow" \
  | cut -d: -f1)
promote_line=$(grep -nF 'Promote the verified digest to the immutable release tag' "$workflow" \
  | cut -d: -f1)
test "$scan_line" -lt "$promote_line" \
  || fail "formal image tag can be created before published digest verification"

if grep -F 'org.opencontainers.image.source' "$workflow" "$dockerfile"; then
  fail "source label would make the first package publication inherit public repository access"
fi

grep -F 'rust:1-alpine@sha256:' "$dockerfile" >/dev/null \
  || fail "Rust builder image is not digest-pinned"
grep -F 'node:22-alpine@sha256:' "$dockerfile" >/dev/null \
  || fail "Node runtime image is not digest-pinned"
grep -F '# syntax=docker/dockerfile:1@sha256:' "$dockerfile" >/dev/null \
  || fail "Dockerfile frontend is not digest-pinned"
grep -F 'ARG NPM_VERSION=12.0.1' "$dockerfile" >/dev/null \
  || fail "npm security update is not pinned"
grep -F 'ARG CODEX_ACP_VERSION=1.1.4' "$dockerfile" >/dev/null \
  || fail "Codex ACP version is not pinned"
grep -F 'ARG CODEX_VERSION=0.144.1' "$dockerfile" >/dev/null \
  || fail "Codex CLI version is not pinned"
test "$(grep -Fc 'cargo build --release --locked' "$dockerfile")" = 2 \
  || fail "both OpenAB build steps must honor the normalized lockfile"
grep -F '/usr/share/licenses/openab/LICENSE' "$dockerfile" >/dev/null \
  || fail "OpenAB license is not installed in the image"
grep -F 'version = "0.9.0"' "$lock_patch" >/dev/null \
  || fail "lockfile patch does not name the stale upstream package version"
grep -F 'version = "0.10.0"' "$lock_patch" >/dev/null \
  || fail "lockfile patch does not normalize the release package version"

grep -F 'read:packages' "$guide" >/dev/null \
  || fail "guide does not document the least-privilege PAT scope"
grep -F -- '--password-stdin' "$guide" >/dev/null \
  || fail "guide does not keep the PAT out of command arguments"
grep -F 'imagePullSecrets' "$guide" >/dev/null \
  || fail "guide does not configure the Kubernetes pull secret"
grep -F 'tag@sha256' "$guide" >/dev/null \
  || fail "guide does not require an immutable tag-plus-digest reference"
grep -F 'remove that repository grant' "$guide" >/dev/null \
  || fail "guide does not remove the public repository Actions grant after publication"

printf 'release contract tests passed\n'
