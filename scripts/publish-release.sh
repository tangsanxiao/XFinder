#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
VERSION="${1:?Usage: publish-release.sh VERSION NOTES_FILE}"
NOTES="${2:?Release notes file required}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && -s "$NOTES" ]] || exit 1
TAG="v$VERSION"
REPO=tangsanxiao/XFinder
[[ "$(git branch --show-current)" == main ]]
[[ "$(git remote get-url origin)" == https://github.com/tangsanxiao/XFinder.git ]]
[[ -z "$(git status --porcelain)" ]] || { echo "Commit reviewed changes first." >&2; exit 1; }
COMMIT="$(git rev-parse HEAD)"
gh auth status
git fetch origin --tags
if git show-ref --verify --quiet "refs/tags/$TAG"; then
    echo "Tag already exists. Inspect its workflow; do not recreate or force-push it." >&2
    exit 1
fi
git merge-base --is-ancestor origin/main HEAD
bash scripts/verify-release.sh "$VERSION" "$COMMIT"
bash scripts/check-release-order.sh "$VERSION"
# This receipt is written only after the documented real A -> B upgrade exercise.
ruby -rjson -rdigest -e '
  r=JSON.parse(File.read("release/upgrade-acceptance.json"))
  abort("Wrong source commit") unless r["sourceCommit"]==ARGV[0]
  abort("Wrong tested archive") unless r["candidateSHA256"]==Digest::SHA256.file(ARGV[1]).hexdigest
  checks=%w[upgradeAndRelaunch unsavedMarkdown externalConflict inFlightFileOperation cancelledInstall offline tamperedArchive finderAutomation stateRestored downloadRecovery installAuthorization platformFiltering cleanMachine performanceRegression]
  abort("Incomplete real upgrade acceptance") unless checks.all? { |k| r.fetch("checks",{})[k]==true }
' "$COMMIT" "release/XFinder-$VERSION-macOS-arm64.zip"
swift format lint --strict --recursive Sources Tests
swift build
FRAMEWORKS=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
if [[ -d "$FRAMEWORKS/Testing.framework" ]]; then
    swift test --disable-xctest --enable-swift-testing \
        -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
        -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
        -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
else
    swift test
fi
swift scripts/update-manifest.swift self-test
[[ "$(git rev-parse HEAD)" == "$COMMIT" && -z "$(git status --porcelain)" ]] || {
    echo "Sources changed during verification; rebuild and repeat acceptance." >&2; exit 1;
}
git push origin main
wait_for_run() {
    local workflow="$1" run_id='' attempt
    for attempt in {1..24}; do
        run_id="$(gh run list --repo "$REPO" --workflow "$workflow" --commit "$COMMIT" --event push --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
        if [[ -n "$run_id" ]]; then
            gh run watch "$run_id" --repo "$REPO" --exit-status
            return
        fi
        sleep 5
    done
    echo "No $workflow run for $COMMIT; inspect Actions." >&2
    return 1
}
wait_for_run CI
ZIP="release/XFinder-$VERSION-macOS-arm64.zip"
# No --clobber: never silently replace an existing release or draft.
gh release create "$TAG" "$ZIP" "$ZIP.sha256" release/appcast.xml \
    --repo "$REPO" --draft --target "$COMMIT" --title "XFinder v$VERSION" --notes-file "$NOTES"
git tag -a "$TAG" "$COMMIT" -m "XFinder $VERSION"
git push origin "refs/tags/$TAG"
wait_for_run Release
[[ "$(gh release view "$TAG" --repo "$REPO" --json isDraft --jq .isDraft)" == false ]]
gh release view "$TAG" --repo "$REPO" --json url --jq .url
