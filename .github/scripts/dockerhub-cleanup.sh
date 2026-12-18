#!/usr/bin/env bash
# Docker Hub retention for slautomaton/factorio-style repos.
#
#  1. Replace-on-push: delete the images that :stable / :<version> pointed to BEFORE this push
#     (now untagged), so re-pushing a tag doesn't leave the old image behind.
#  2. Keep only the newest KEEP_VERSIONS version tags (x.y.z). Older version tags are deleted,
#     then their images. "stable" and non-version tags are never touched.
#
# Safety: the registry refuses to delete a manifest that is still referenced by any tag (403),
# so a still-used image can't be removed. Every failure is a warning; this script never fails the build.
#
# Required env:
#   DH_NAMESPACE     Docker Hub namespace (e.g. slautomaton)
#   DH_REPO          repository name     (e.g. factorio)
#   DH_USERNAME      Docker Hub username for auth
#   DH_DELETE_TOKEN  personal access token with Read, Write, Delete
#   OLD_DIGESTS      space-separated digests the tags pointed to before the push (may be empty)
#   NEW_DIGEST       digest just pushed (never deleted)
# Optional:
#   KEEP_VERSIONS    default 10
#   DRY_RUN          "true" = log what would be deleted, delete nothing

set -uo pipefail

KEEP_VERSIONS="${KEEP_VERSIONS:-10}"
DRY_RUN="${DRY_RUN:-false}"
HUB="https://hub.docker.com"
REGISTRY="https://registry-1.docker.io"
REPO_PATH="${DH_NAMESPACE}/${DH_REPO}"

warn() { echo "::warning::$*"; }
note() { echo "$*"; }

if [[ -z "${DH_DELETE_TOKEN:-}" ]]; then
    warn "DOCKERHUB_DELETE_TOKEN secret is not set; skipping Docker Hub cleanup."
    exit 0
fi
if ! [[ "${KEEP_VERSIONS}" =~ ^[1-9][0-9]*$ ]]; then
    warn "KEEP_VERSIONS must be a positive integer (got '${KEEP_VERSIONS}'); skipping cleanup."
    exit 0
fi

# Registry bearer token with delete scope (HTTP basic auth: username + PAT).
REG_TOKEN=$(curl -fsS -u "${DH_USERNAME}:${DH_DELETE_TOKEN}" \
    "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${REPO_PATH}:pull,push,delete" \
    | jq -r '.token // .access_token // empty') || REG_TOKEN=""
if [[ -z "${REG_TOKEN}" ]]; then
    warn "Could not get a registry token with delete scope (check DOCKERHUB_DELETE_TOKEN permissions); skipping cleanup."
    exit 0
fi
echo "::add-mask::${REG_TOKEN}"

# Delete one manifest by digest. Never deletes NEW_DIGEST.
delete_digest() {
    local digest="$1" why="$2" code
    if [[ -z "${digest}" || "${digest}" == "${NEW_DIGEST}" ]]; then
        return 0
    fi
    if ! [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
        warn "Skipping malformed digest '${digest}'"
        return 0
    fi
    if [[ "${DRY_RUN}" == "true" ]]; then
        note "[dry-run] would delete ${digest} (${why})"
        return 0
    fi
    code=$(curl -sS -o /dev/null -w '%{http_code}' -X DELETE \
        -H "Authorization: Bearer ${REG_TOKEN}" \
        "${REGISTRY}/v2/${REPO_PATH}/manifests/${digest}") || code="000"
    case "${code}" in
        200|202) note "Deleted ${digest} (${why})" ;;
        404)     note "Already gone: ${digest} (${why})" ;;
        403)     note "Kept ${digest}: still referenced by a tag (${why})" ;;
        500)     note "Deletion of ${digest} accepted with 500; Docker Hub retries in the background (${why})" ;;
        *)       warn "Unexpected HTTP ${code} deleting ${digest} (${why})" ;;
    esac
}

# ---- 1. Replace-on-push --------------------------------------------------------------------
declare -A seen=()
for d in ${OLD_DIGESTS:-}; do
    [[ -n "${seen[$d]:-}" ]] && continue
    seen[$d]=1
    delete_digest "$d" "previous image of a re-pushed tag"
done

# ---- 2. Keep the newest KEEP_VERSIONS version tags -----------------------------------------
# Hub API bearer token (for tag deletion).
HUB_TOKEN=$(curl -fsS -X POST "${HUB}/v2/auth/token" -H 'Content-Type: application/json' \
    -d "$(jq -n --arg u "${DH_USERNAME}" --arg p "${DH_DELETE_TOKEN}" '{identifier: $u, secret: $p}')" \
    | jq -r '.access_token // .token // empty') || HUB_TOKEN=""
if [[ -z "${HUB_TOKEN}" ]]; then
    warn "Could not get a Docker Hub API token; skipping version-tag retention."
    exit 0
fi
echo "::add-mask::${HUB_TOKEN}"

# List all tags as "name<TAB>digest" (follows pagination).
tags_tsv=""
url="${HUB}/v2/namespaces/${DH_NAMESPACE}/repositories/${DH_REPO}/tags?page_size=100"
while [[ -n "${url}" && "${url}" != "null" ]]; do
    page=$(curl -fsS -H "Authorization: Bearer ${HUB_TOKEN}" "${url}") || { warn "Could not list tags; skipping version-tag retention."; exit 0; }
    tags_tsv+=$(jq -r '.results[] | "\(.name)\t\(.digest // "")"' <<<"${page}")$'\n'
    url=$(jq -r '.next // empty' <<<"${page}")
done

# Only strict x.y.z tags take part; newest first by version order.
mapfile -t versions < <(awk -F'\t' '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+$/ {print $1}' <<<"${tags_tsv}" | sort -rV)
note "Version tags found: ${#versions[@]} (keeping newest ${KEEP_VERSIONS})"
if (( ${#versions[@]} <= KEEP_VERSIONS )); then
    exit 0
fi

stable_digest=$(awk -F'\t' '$1 == "stable" {print $2}' <<<"${tags_tsv}")
for tag in "${versions[@]:KEEP_VERSIONS}"; do
    digest=$(awk -F'\t' -v t="${tag}" '$1 == t {print $2}' <<<"${tags_tsv}")
    if [[ -n "${digest}" && ( "${digest}" == "${NEW_DIGEST}" || "${digest}" == "${stable_digest}" ) ]]; then
        note "Keeping tag ${tag}: it points at the current image"
        continue
    fi
    if [[ "${DRY_RUN}" == "true" ]]; then
        note "[dry-run] would delete tag ${tag} and image ${digest}"
        continue
    fi
    code=$(curl -sS -o /dev/null -w '%{http_code}' -X DELETE \
        -H "Authorization: Bearer ${HUB_TOKEN}" \
        "${HUB}/v2/repositories/${DH_NAMESPACE}/${DH_REPO}/tags/${tag}/") || code="000"
    case "${code}" in
        200|202|204) note "Deleted tag ${tag}"; delete_digest "${digest}" "image of pruned tag ${tag}" ;;
        404)         note "Tag ${tag} already gone"; delete_digest "${digest}" "image of pruned tag ${tag}" ;;
        *)           warn "Unexpected HTTP ${code} deleting tag ${tag}; Docker Hub may have changed this endpoint" ;;
    esac
done
exit 0
