# Private usage-emission image

This guide installs the privately distributed OpenAB image built from upstream
OpenAB `v0.10.0-beta.2` plus the single usage-emission patch at commit
`c002be53146d0d271a4a199970e8d66ee34d6c5b`.

The source fork and this guide are public. The prebuilt container image is
private. Private GHCR access controls convenient binary distribution; it does
not prevent anyone from building the MIT-licensed public source, and it cannot
prevent an authorized recipient from redistributing downloaded bytes.

## Owner: grant one person read access

The public fork has no package write permission. First publication is performed
by the owner-only private `victorchutw/openab-command-center` repository, and
the image intentionally omits the `org.opencontainers.image.source` label.
This prevents the public source repository from becoming a package access
boundary.

1. Open the `victorchutw/openab` package under the `victorchutw` profile and
   select **Package settings**.
2. Confirm the package visibility is **Private**.
3. Confirm inherited access names only the private publisher repository. At
   release time that repository has only the owner as a collaborator.
4. After the immutable release is complete, clear **Inherit access from
   repository** and remove the publisher under **Manage Actions access** before
   configuring granular consumer access.
5. Under **Manage access**, invite the intended GitHub username with the
   **Read** role only.
6. Remove the user from **Manage access** when access should end. Existing local
   copies cannot be remotely revoked.

No consumer is granted access by the release workflow.

## Consumer: authenticate without exposing the token

Each authorized consumer creates their own classic personal access token with
the least-privilege `read:packages` scope. Do not share a token between people
or place it in a repository, shell history, Helm values, or Kubernetes
manifest.

```bash
read -r -p 'GitHub username: ' GHCR_USERNAME
read -r -s -p 'GHCR token: ' GHCR_TOKEN
printf '\n'
printf '%s' "$GHCR_TOKEN" \
  | docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
unset GHCR_TOKEN
```

The owner supplies the published digest out of band. Always use the immutable
`tag@sha256:digest` shape, not the tag alone:

```bash
IMAGE_NAME='ghcr.io/victorchutw/openab'
IMAGE_TAG='0.10.0-beta.2-codex-usage.2'
IMAGE_DIGEST='sha256:<digest-provided-by-owner>'
IMAGE_REF="${IMAGE_NAME}:${IMAGE_TAG}@${IMAGE_DIGEST}"

docker pull "$IMAGE_REF"
docker run --rm --entrypoint openab "$IMAGE_REF" --version
docker run --rm --entrypoint codex-acp "$IMAGE_REF" --version
docker run --rm --entrypoint codex "$IMAGE_REF" --version
```

Expected versions are:

- `openab 0.10.0`
- `@agentclientprotocol/codex-acp 1.1.4`
- `codex-cli 0.144.1`

Inspect the attached BuildKit provenance and SBOM after authenticating to GHCR:

```bash
docker buildx imagetools inspect "$IMAGE_REF" \
  --format '{{json .Provenance}}' | jq .
docker buildx imagetools inspect "$IMAGE_REF" \
  --format '{{json .SBOM}}' | jq .
```

## Kubernetes or k3s

Create the pull secret in the same namespace as OpenAB without placing the PAT
in a process argument. This reuses Docker's `--password-stdin` flow and stores
only a short-lived Docker configuration file before Kubernetes receives it:

```bash
read -r -p 'GitHub username: ' GHCR_USERNAME
read -r -s -p 'GHCR token: ' GHCR_TOKEN
printf '\n'

GHCR_CONFIG_DIR=$(mktemp -d)
trap 'rm -rf "$GHCR_CONFIG_DIR"' EXIT
printf '%s' "$GHCR_TOKEN" \
  | DOCKER_CONFIG="$GHCR_CONFIG_DIR" \
      docker login ghcr.io --username "$GHCR_USERNAME" --password-stdin
unset GHCR_TOKEN

kubectl --namespace openab create secret generic openab-ghcr \
  --type kubernetes.io/dockerconfigjson \
  --from-file=.dockerconfigjson="$GHCR_CONFIG_DIR/config.json" \
  --dry-run=client \
  --output yaml \
  | kubectl apply --filename -
```

Reference the secret and exact image digest in Helm values:

```yaml
imagePullSecrets:
  - name: openab-ghcr

agents:
  codex:
    image:
      repository: ghcr.io/victorchutw/openab
      tag: "0.10.0-beta.2-codex-usage.2@sha256:<digest-provided-by-owner>"
      pullPolicy: IfNotPresent
```

Confirm the running pod reports the same image ID:

```bash
kubectl --namespace openab get pods \
  --output custom-columns='NAME:.metadata.name,IMAGE:.spec.containers[*].image,IMAGE_ID:.status.containerStatuses[*].imageID'
```

If access is revoked, existing nodes may still start the cached image with
`IfNotPresent`. Delete the local cached image when immediate local revocation is
required.
