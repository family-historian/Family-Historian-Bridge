#!/usr/bin/env bash
# Point local `release` at vX.Y.Z plus one commit that strips internal-only files and folders
# (LAN addresses, Forgejo API recipes, dev-only folders).
# Usage: scripts/build-release-branch.sh X.Y.Z [ref]
# `ref` defaults to the tag; pass `main` to also pick up doc-only commits made after tagging.
# Tags still carry the full tree; only the `release` branch head is filtered.
set -euo pipefail

VERSION="${1:?usage: build-release-branch.sh X.Y.Z}"
TAG="v${VERSION}"
REF="${2:-$TAG}"
# Files or whole folders.
INTERNAL_PATHS=(
  docs/agents/issue-tracker.md
  docs/release.md
  Teaching
  .claude
  .serena
)

# INTERNAL_PATHS are repo-root paths; from a subfolder, ls-tree would match nothing.
cd "$(git rev-parse --show-toplevel)"
git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null || { echo "no tag ${TAG}" >&2; exit 1; }

INDEX="$(mktemp)"; rm -f "$INDEX"
trap 'rm -f "$INDEX"' EXIT
export GIT_INDEX_FILE="$INDEX"
git read-tree "${REF}^{tree}"
# update-index takes file paths only, so expand folders to the files under them.
REMOVED=()
while IFS= read -r -d '' path; do REMOVED+=("$path"); done \
  < <(git ls-tree -r -z --name-only "${REF}^{tree}" -- "${INTERNAL_PATHS[@]}")
if ((${#REMOVED[@]})); then git update-index --force-remove -- "${REMOVED[@]}"; fi
TREE="$(git write-tree)"
# set -e can't see a failure inside the process substitution above, so verify the result.
LEFT="$(git ls-tree -r --name-only "$TREE" -- "${INTERNAL_PATHS[@]}")"
[[ -z "$LEFT" ]] || { printf 'internal paths still in release tree:\n%s\n' "$LEFT" >&2; exit 1; }
COMMIT="$(git commit-tree "$TREE" -p "${REF}^{commit}" -m "Release ${TAG} (public tree: internal-only files removed)")"
unset GIT_INDEX_FILE

git branch -f release "$COMMIT"
echo "release -> $COMMIT (${REF} minus ${#REMOVED[@]} internal files)"
