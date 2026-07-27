#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_root=$(git -C "$release_dir" rev-parse --show-toplevel)
workflow="$repo_root/.github/workflows/validate-usage-emission-release.yml"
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

test "$(grep -Fc 'fetch-depth: 2' "$workflow")" = 2 \
  || fail "each exact source checkout must fetch its fixed parent"
grep -F 'release/usage-emission-v0.10.0-beta.2' "$workflow" >/dev/null \
  || fail "workflow does not name the fixed release branch"
grep -F 'usage-emission-v0.10.0-beta.2.5' "$workflow" >/dev/null \
  || fail "workflow does not name the fixed annotated tag"
grep -F 'ubuntu-24.04-arm' "$workflow" >/dev/null \
  || fail "workflow does not validate on a native arm64 runner"

if grep -En \
  'packages:[[:space:]]*write|docker/login-action|actions/attest|push:[[:space:]]*true|^[[:space:]]{2}publish:' \
  "$workflow"; then
  fail "public release workflow must never publish a package"
fi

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
grep -F 'public fork has no package write permission' "$guide" >/dev/null \
  || fail "guide does not explain the private publisher boundary"
grep -F '{{json .Provenance}}' "$guide" >/dev/null \
  || fail "guide does not verify attached provenance"
grep -F '{{json .SBOM}}' "$guide" >/dev/null \
  || fail "guide does not verify the attached SBOM"

printf 'release contract tests passed\n'
