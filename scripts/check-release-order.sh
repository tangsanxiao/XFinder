#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?Version required}"
REPO=tangsanxiao/XFinder
WORK="$(mktemp -d "${TMPDIR:-/tmp}/xfinder-release-order.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# Collection queries distinguish "no releases" from authentication/network failure.
gh api --paginate --slurp "repos/$REPO/releases?per_page=100" > "$WORK/releases.json"
LATEST="$(ruby -rjson -e 'r=JSON.parse(File.read(ARGV[0])).flatten.select { |r| !r["draft"] && !r["prerelease"] && r["tag_name"].match?(/\Av?\d+\.\d+\.\d+\z/) }.max_by { |r| r["tag_name"].delete_prefix("v").split(".").map(&:to_i) }; puts r["tag_name"] if r' "$WORK/releases.json")"
if [[ -n "$LATEST" ]]; then
    ruby -e 'a,b=ARGV.map { |s| abort("Invalid stable version") unless s.match?(/\Av?\d+\.\d+\.\d+\z/); s.delete_prefix("v").split(".").map(&:to_i) }; abort("New release must be newer than latest published stable version") unless (a <=> b) == 1' "$VERSION" "$LATEST"
    gh release view "$LATEST" --repo "$REPO" --json assets > "$WORK/assets.json"
    if ruby -rjson -e 'exit(JSON.parse(File.read(ARGV[0]))["assets"].any? { |a| a["name"] == "appcast.xml" } ? 0 : 1)' "$WORK/assets.json"; then
        gh release download "$LATEST" --repo "$REPO" --dir "$WORK" --pattern appcast.xml
        ruby -rrexml/document -e '
          ns={"s"=>"http://www.andymatuschak.org/xml-namespaces/sparkle"}
          builds=ARGV.map { |p| d=REXML::Document.new(File.read(p)); n=REXML::XPath.first(d,"/rss/channel/item/s:version",ns); abort("Missing build") unless n; Integer(n.text,10) }
          abort("Build number must increase") unless builds[0] > builds[1]
        ' "$ROOT_DIR/release/appcast.xml" "$WORK/appcast.xml"
    fi
fi
