#!/usr/bin/env bash
# Print the "what changed" part of a GitHub Release's notes, in Markdown.
#   release-notes.sh <openwrt_version> <headscale_version> [<commit> [<tag>]]
# <tag> is the release being made. A version number (vX.Y.Z) adds its section from
# CHANGELOG.md, and its previous release is the last version. Otherwise (pre-release
# owrt<ver>-hs<ver>-<date>-<sha>) it is the newest tag of either kind. Only ancestors
# of <commit> (default HEAD) count. The notes list the
# conventional-commit subjects since that tag, grouped by type, and any
# OpenWrt/headscale version change. Needs the full history and tags
# (actions/checkout with fetch-depth: 0).
# Env: GITHUB_REPOSITORY (owner/repo) turns commit ids into links.
set -euo pipefail

owrt="${1:?openwrt version}"
hs="${2:?headscale version}"
head="$(git rev-parse --verify "${3:-HEAD}^{commit}")"
repo="${GITHUB_REPOSITORY:-}"

link() { # <sha>
	if [ -n "$repo" ]; then
		printf '[%s](https://github.com/%s/commit/%s)' "${1::7}" "$repo" "$1"
	else
		printf '%s' "${1::7}"
	fi
}

# newest first; a tag on <commit> itself (a rebuild) gives "no source changes"
tag="${4:-}"
kinds=('owrt*' 'v[0-9]*')
if [[ "$tag" = v* ]]; then
	kinds=('v[0-9]*')
	awk -v h="## [${tag#v}] - " '
		/^## / { if (found) exit; if (index($0, h) == 1) { found = 1; next } }
		found { sub(/^###/, "####"); print }
	' "$(dirname "$0")/../CHANGELOG.md" | sed '/./,$!d'
	printf '\n### Commits\n\n'
fi
prev="$(git tag --list "${kinds[@]}" --merged "$head" --sort=-creatordate | grep -vxF "$tag" | head -n1 || true)"

if [ -z "$prev" ]; then
	echo "First release: all changes up to this commit."
	range="$head"
else
	if [ -n "$repo" ]; then
		echo "Changes since [\`$prev\`](https://github.com/$repo/compare/$prev...${head})."
	else
		echo "Changes since \`$prev\`."
	fi
	range="$prev..$head"
	# tag: owrt<openwrt>-hs<headscale>-<date>-<sha>; a version tag doesn't name them
	if [[ "$prev" = owrt* ]]; then
		rest="${prev#owrt}"
		prev_owrt="${rest%%-hs*}"
		rest="${rest#*-hs}"
		prev_hs="${rest%%-*}"
		vers=""
		[ "$prev_owrt" != "$owrt" ] && vers+="- OpenWrt ${prev_owrt} → ${owrt}"$'\n'
		[ "$prev_hs" != "$hs" ] && vers+="- headscale ${prev_hs} → ${hs}"$'\n'
		if [ -n "$vers" ]; then
			printf '\n### Component updates\n\n%s' "$vers"
		fi
	fi
fi

declare -A sections=()
order=(feat fix other)
declare -A titles=([feat]="Features" [fix]="Fixes" [other]="Other changes")
re='^([a-z]+)(\([^)]*\))?(!)?: (.*)$'

while IFS=$'\x1f' read -r -d $'\x1e' sha subject body; do
	sha="${sha#$'\n'}"
	[ -n "$sha" ] || continue
	type=other text="$subject" bang=""
	if [[ "$subject" =~ $re ]]; then
		case "${BASH_REMATCH[1]}" in
			feat) type=feat ;;
			fix) type=fix ;;
		esac
		bang="${BASH_REMATCH[3]}"
		text="${BASH_REMATCH[1]}${BASH_REMATCH[2]}: ${BASH_REMATCH[4]}"
		if [ "$type" != other ]; then
			scope="${BASH_REMATCH[2]#(}"
			text="${scope:+**${scope%)}:** }${BASH_REMATCH[4]}"
		fi
	fi
	if [ -n "$bang" ] || grep -q '^BREAKING[ -]CHANGE:' <<<"$body"; then
		text="**BREAKING:** $text"
	fi
	sections[$type]+="- $text ($(link "$sha"))"$'\n'
done < <(git log --no-merges --format='%H%x1f%s%x1f%b%x1e' "$range")

any=""
for t in "${order[@]}"; do
	[ -n "${sections[$t]:-}" ] || continue
	any=1
	printf '\n### %s\n\n%s' "${titles[$t]}" "${sections[$t]}"
done
[ -n "$any" ] || printf '\nNo source changes (rebuild with the versions above).\n'

if [ -n "$repo" ]; then
	printf '\nFull history: [CHANGELOG.md](https://github.com/%s/blob/%s/CHANGELOG.md)\n' "$repo" "$head"
fi
