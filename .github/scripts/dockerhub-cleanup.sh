#!/usr/bin/env bash
# Docker Hub retention for slautomaton/factorio-style repos.
#
#  1. Replace-on-push: delete the images that :stable / :<version> pointed to BEFORE this push,
#     but only once no tag points at them any more (e.g. after the weekly rebuild moves both tags).
#  2. Keep only the newest KEEP_VERSIONS version tags (x.y.z). Older version tags are deleted,
#     then their images (again only if no other tag still points at them).
#     "stable" and non-version tags are never touched.
#
# Safety: Docker Hub does NOT refuse to delete a manifest that a tag still points to. Deleting by
# digest removes every tag on it (that's how 2.1.25 was lost when 2.1.28 shipped). So this script
# reads the full tag list first and never deletes a digest that any remaining tag references.
# If the tag list can't be read, nothing is deleted. Every failure is a warning; the build never fails.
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

# ---- Auth ----------------------------------------------------------------------------------
# Hub API token (tag list + tag deletion).
HUB_TOKEN=$(curl -fsS -X POST "${HUB}/v2/auth/token" -H 'Content-Type: application/json' \
    -d "$(jq -n --arg u "${DH_USERNAME}" --arg p "${DH_DELETE_TOKEN}" '{identifier: $u, secret: $p}')" \
    | jq -r '.access_token // .token // empty') || HUB_TOKEN=""
if [[ -z "${HUB_TOKEN}" ]]; then
    warn "Could not get a Docker Hub API token; skipping cleanup."
    exit 0
fi
echo "::add-mask::${HUB_TOKEN}"

# Registry token with delete scope (manifest deletion by digest).
REG_TOKEN=$(curl -fsS -u "${DH_USERNAME}:${DH_DELETE_TOKEN}" \
    "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${REPO_PATH}:pull,push,delete" \
    | jq -r '.token // .access_token // empty') || REG_TOKEN=""
if [[ -z "${REG_TOKEN}" ]]; then
    warn "Could not get a registry token with delete scope (check DOCKERHUB_DELETE_TOKEN permissions); skipping cleanup."
    exit 0
fi
echo "::add-mask::${REG_TOKEN}"

# ---- Current tags: the source of truth for what must be kept --------------------------------
declare -A TAG_DIGEST=()      # tag name -> digest
tag_lines=""
url="${HUB}/v2/namespaces/${DH_NAMESPACE}/repositories/${DH_REPO}/tags?page_size=100"
while [[ -n "${url}" && "${url}" != "null" ]]; do
    page=$(curl -fsS -H "Authorization: Bearer ${HUB_TOKEN}" "${url}") || {
        warn "Could not list tags; skipping cleanup (nothing deleted)."
        exit 0
    }
    tag_lines+=$(jq -r '.results[] | "\(.name)\t\(.digest // "")"' <<<"${page}")$'\n'
    url=$(jq -r '.next // empty' <<<"${page}")
done
while IFS=$'\t' read -r name digest; do
    [[ -n "${name}" ]] && TAG_DIGEST["${name}"]="${digest}"
done <<<"${tag_lines}"
if (( ${#TAG_DIGEST[@]} == 0 )); then
    warn "Tag list came back empty; skipping cleanup (nothing deleted)."
    exit 0
fi

# Tags that still point at a digest (space-separated), ignoring tags we've deleted in this run.
declare -A DELETED_TAG=()
tags_on() {
    local digest="$1" t out=""
    for t in "${!TAG_DIGEST[@]}"; do
        [[ -n "${DELETED_TAG[$t]:-}" ]] && continue
        [[ "${TAG_DIGEST[$t]}" == "${digest}" ]] && out+="${t} "
    done
    echo "${out% }"
}

# Delete one manifest by digest, only if nothing still references it.
delete_digest() {
    local digest="$1" why="$2" code refs
    if [[ -z "${digest}" || "${digest}" == "${NEW_DIGEST}" ]]; then
        return 0
    fi
    if ! [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
        warn "Skipping malformed digest '${digest}'"
        return 0
    fi
    refs=$(tags_on "${digest}")
    if [[ -n "${refs}" ]]; then
        note "Kept ${digest}: still tagged ${refs} (${why})"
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
        403)     note "Kept ${digest}: registry refused (${why})" ;;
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
mapfile -t versions < <(printf '%s\n' "${!TAG_DIGEST[@]}" | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -rV)
note "Version tags found: ${#versions[@]} (keeping newest ${KEEP_VERSIONS})"
if (( ${#versions[@]} <= KEEP_VERSIONS )); then
    exit 0
fi

stable_digest="${TAG_DIGEST[stable]:-}"
for tag in "${versions[@]:KEEP_VERSIONS}"; do
    digest="${TAG_DIGEST[$tag]}"
    if [[ -n "${digest}" && ( "${digest}" == "${NEW_DIGEST}" || "${digest}" == "${stable_digest}" ) ]]; then
        note "Keeping tag ${tag}: it points at the current image"
        continue
    fi
    if [[ "${DRY_RUN}" == "true" ]]; then
        note "[dry-run] would delete tag ${tag}"
        DELETED_TAG["${tag}"]=1
        delete_digest "${digest}" "image of pruned tag ${tag}"
        continue
    fi
    code=$(curl -sS -o /dev/null -w '%{http_code}' -X DELETE \
        -H "Authorization: Bearer ${HUB_TOKEN}" \
        "${HUB}/v2/repositories/${DH_NAMESPACE}/${DH_REPO}/tags/${tag}/") || code="000"
    case "${code}" in
        200|202|204|404)
            if [[ "${code}" == "404" ]]; then note "Tag ${tag} already gone"; else note "Deleted tag ${tag}"; fi
            DELETED_TAG["${tag}"]=1
            delete_digest "${digest}" "image of pruned tag ${tag}"
            ;;
        *)  warn "Unexpected HTTP ${code} deleting tag ${tag}; Docker Hub may have changed this endpoint" ;;
    esac
done
exit 0
