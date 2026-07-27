#!/usr/bin/env bash
set -euo pipefail

release_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
image_ref=${1:?usage: scan-image.sh IMAGE}
cache_dir=${2:-"${RUNNER_TEMP:-/tmp}/openab-trivy-cache"}

# shellcheck disable=SC1091
source "$release_dir/release.env"

output_dir=$(mktemp -d)
cleanup() {
  rm -rf "$output_dir"
}
trap cleanup EXIT
mkdir -p "$cache_dir"

trivy_env=()
for variable in TRIVY_USERNAME TRIVY_PASSWORD; do
  if test -n "${!variable:-}"; then
    trivy_env+=(--env "$variable")
  fi
done

run_scan() {
  local scanner=$1
  local output_file=$2
  shift 2

  if ! docker run --rm \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v "$cache_dir:/root/.cache/" \
    -v "$output_dir:/output" \
    "${trivy_env[@]}" \
    "$TRIVY_IMAGE" \
    image \
      --scanners "$scanner" \
      --exit-code 1 \
      --no-progress \
      --skip-version-check \
      --disable-telemetry \
      --timeout 15m \
      --format json \
      --output "/output/$output_file" \
      "$@" \
      "$image_ref"; then
    jq \
      '[.Results[]? | {
        target: .Target,
        vulnerabilities: (.Vulnerabilities // []),
        secrets: (.Secrets // [])
      } | select((.vulnerabilities | length) > 0 or (.secrets | length) > 0)]' \
      "$output_dir/$output_file"
    return 1
  fi
}

run_scan secret secrets.json
run_scan vuln critical.json --severity CRITICAL

jq -e '[.Results[]?.Secrets[]?] | length == 0' "$output_dir/secrets.json" >/dev/null
jq -e '[.Results[]?.Vulnerabilities[]?] | length == 0' "$output_dir/critical.json" >/dev/null

printf 'security scan passed for %s (secrets=0, critical vulnerabilities=0)\n' "$image_ref"
