#!/bin/bash
# Publishes an App Store screenshot set for Hark's review as the GitHub Actions artifact
# store-screenshots-<version>, the way qa-screenshots.py publishes a build's QA set: a zip on a
# temporary draft release, then the "QA screenshots" workflow (kind=store) makes it an artifact
# and deletes the release. Never uploads anything to App Store Connect.
#
#   scripts/store-screenshots-upload.sh 1.1.1 <dir with the PNGs, panorama.png, manifest.json> [ref]
set -euo pipefail
version=$1 dir=$2 ref=${3:-main}
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version like 1.1.1"; exit 1; }
test -f "$dir/manifest.json" || { echo "no manifest.json in $dir"; exit 1; }
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
tag="store-screenshots-$version-$(date +%s)"
zip=$(mktemp -d)/store-screenshots-$version.zip
(cd "$dir" && zip -q -r "$zip" ./*.png manifest.json)
gh release create "$tag" "$zip" --repo "$repo" --draft --title "$tag" \
    --notes "Temporary: the QA screenshots workflow publishes this as an artifact and deletes it." >/dev/null
started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
gh workflow run qa-screenshots.yml --repo "$repo" --ref "$ref" -f build="$version" -f release="$tag" -f kind=store
run_id=""
for _ in $(seq 1 30); do
    sleep 5
    run_id=$(gh run list --repo "$repo" --workflow qa-screenshots.yml --event workflow_dispatch --limit 5 \
        --json databaseId,createdAt -q "[.[] | select(.createdAt >= \"$started\")][0].databaseId")
    [ -n "$run_id" ] && break
done
[ -n "$run_id" ] || { echo "The workflow run didn't start"; exit 1; }
gh run watch "$run_id" --repo "$repo" --exit-status >/dev/null
gh api "repos/$repo/actions/runs/$run_id/artifacts" -q '.artifacts[].name' | grep -qx "store-screenshots-$version" ||
    { echo "Run $run_id finished without the artifact"; exit 1; }
echo "STORE SCREENSHOTS READY $version, run $run_id"
