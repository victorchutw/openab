#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
image_ref=${1:?usage: smoke-image.sh IMAGE [PLATFORM]}
platform=${2:-}

# shellcheck disable=SC1091
source "$release_dir/release.env"

docker_run=(docker run --rm)
if test -n "$platform"; then
  docker_run+=(--platform "$platform")
fi

test "$("${docker_run[@]}" --entrypoint openab "$image_ref" --version)" = "openab $OPENAB_VERSION"
"${docker_run[@]}" --entrypoint openab "$image_ref" --help >/dev/null
test "$("${docker_run[@]}" --entrypoint codex-acp "$image_ref" --version)" = \
  "@agentclientprotocol/codex-acp $CODEX_ACP_VERSION"
test "$("${docker_run[@]}" --entrypoint codex "$image_ref" --version)" = \
  "codex-cli $CODEX_VERSION"
"${docker_run[@]}" --entrypoint codex "$image_ref" --help >/dev/null
test "$("${docker_run[@]}" --entrypoint npm "$image_ref" --version)" = "$NPM_VERSION"

# The environment checks intentionally expand inside the container shell.
# shellcheck disable=SC2016
"${docker_run[@]}" --entrypoint sh "$image_ref" -c '
  set -eu
  command -v git
  command -v gh
  command -v bwrap
  command -v socat
  command -v rg
  command -v tini
  test -r /usr/share/licenses/openab/LICENSE
  test -r /usr/share/licenses/openab/THIRD_PARTY_NOTICES.md
  test "$OPENAB_AGENT_COMMAND" = codex-acp
  test "$OPENAB_AGENT_AUTH_COMMAND" = "codex login --device-auth"
' >/dev/null

container_args=(docker run -d -i)
if test -n "$platform"; then
  container_args+=(--platform "$platform")
fi
container_args+=(--entrypoint codex-acp "$image_ref")

container_id=$("${container_args[@]}")
attach_log=$(mktemp)
cleanup() {
  docker rm -f "$container_id" >/dev/null 2>&1 || true
  rm -f "$attach_log"
}
trap cleanup EXIT

init_request='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"release-smoke-test","version":"0.0.1"}}}'
printf '%s\n' "$init_request" | docker attach --no-stdin=false "$container_id" >"$attach_log" 2>&1 &
attach_pid=$!

response=
for _attempt in $(seq 1 30); do
  response=$(docker logs "$container_id" 2>/dev/null | sed -n '/^{/p' | head -n 1)
  if test -n "$response"; then
    break
  fi
  sleep 1
done

docker rm -f "$container_id" >/dev/null 2>&1 || true
container_id=
wait "$attach_pid" 2>/dev/null || true
printf '%s\n' "$response" \
  | jq -e '.result.agentInfo.name == "@agentclientprotocol/codex-acp"' >/dev/null

printf 'runtime smoke test passed for %s%s\n' \
  "$image_ref" "${platform:+ ($platform)}"
