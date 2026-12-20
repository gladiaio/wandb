#!/usr/bin/env bash
# The plan of a release run: which upstream version to build, under which tag, on which channel.
# Reads upstream's tag refs (`git ls-remote --tags`: "<sha>\trefs/tags/vX.Y.Z", an annotated tag's "^{}" line too) on stdin and
# LINE, REV, VERSION, FORCE, GITHUB_REPOSITORY, GITHUB_OUTPUT from the environment; talks to this
# repository's releases with gh.
#
# The channel is what keeps an unvetted upstream out of gladia-enterprise's images, which install the
# Latest release: "latest" only for the newest upstream release of the vetted line (LINE), "prerelease"
# for anything else. A release that exists is not rebuilt, but the vetted one is put back as Latest
# when it is not (after a pull request changed LINE, or a hand edit).
set -euo pipefail

: "${LINE:?}" "${REV:?}" "${GITHUB_REPOSITORY:?}" "${GITHUB_OUTPUT:?}"
refs="$(cat)"
# X.Y.Z tags only: no release candidate, no other tag family
versions="$(sed -n 's#^[0-9a-f]\{40\}[[:space:]]refs/tags/v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$#\1#p' <<<"$refs" | sort -V)"
newest="$(tail -n 1 <<<"$versions")"
vetted="$(grep -E "^${LINE//./\\.}\.[0-9]+$" <<<"$versions" | tail -n 1 || true)"
if [ -z "$vetted" ]; then
    echo "::error::upstream has no X.Y.Z tag on the vetted line ${LINE}"
    exit 1
fi

version="${VERSION:-}"
version="${version#v}"
[ -n "$version" ] || version="$vetted"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "::error::upstream version is not X.Y.Z: ${version:0:200}"
    exit 1
fi
# an annotated tag lists its tag object, then its commit as "<ref>^{}": the commit is the last of the two
commit="$(awk -v ref="refs/tags/v${version}" '$2 == ref || $2 == ref "^{}" { sha = $1 } END { print sha }' <<<"$refs")"
if [[ ! "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    echo "::error::upstream has no tag v${version}"
    exit 1
fi
if [ "$newest" != "$vetted" ]; then
    echo "::warning::upstream ${newest} is above the vetted line ${LINE}: run this workflow with version=${newest} for a pre-release to vet, then change LINE"
fi

channel=prerelease
[ "$version" != "$vetted" ] || channel=latest
tag="v${version}-gladia.${REV}"
build=true
if gh release view "$tag" -R "$GITHUB_REPOSITORY" >/dev/null 2>&1 && [ "${FORCE:-false}" != "true" ]; then
    build=false
    echo "$tag is released: nothing to build"
    if [ "$channel" = "latest" ]; then
        latest="$(gh release view -R "$GITHUB_REPOSITORY" --json tagName --jq .tagName 2>/dev/null || true)"
        if [ "$latest" != "$tag" ]; then
            echo "Latest is ${latest:-unset}: $tag takes it"
            gh release edit "$tag" -R "$GITHUB_REPOSITORY" --prerelease=false --latest
        fi
    fi
fi
{
    echo "version=$version"
    echo "commit=$commit"
    echo "tag=$tag"
    echo "channel=$channel"
    echo "build=$build"
} >> "$GITHUB_OUTPUT"
echo "plan: $version ($commit) -> $tag, channel $channel, build $build"
