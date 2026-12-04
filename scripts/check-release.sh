#!/bin/bash
# Checks that a release tag matches the project before anything is published (AGENTS.md,
# "Making a GitHub release", checks 1 to 4). The release workflow runs it on the pushed tag; run
# it yourself before tagging.
#
#   scripts/check-release.sh v1.2.0            # before tagging: the tag must not exist yet
#   scripts/check-release.sh v1.2.0 --tagged   # in CI: the tag exists and points at HEAD
set -euo pipefail

tag="${1:?usage: check-release.sh vX.Y.Z[-beta.N|-rc.N] [--tagged]}"
tagged="${2:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
project="$root/Nab.xcodeproj/project.pbxproj"
cd "$root"

fail() { echo "error: $*" >&2; exit 1; }
ok() { echo "✓ $*"; }

[[ "$tag" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)(-(beta|rc)\.[0-9]+)?$ ]] \
    || fail "$tag isn't vX.Y.Z, vX.Y.Z-beta.N or vX.Y.Z-rc.N."
version="${BASH_REMATCH[1]}"

# 1. A clean, pushed tree.
[[ -z "$(git status --porcelain)" ]] || fail "The working tree has uncommitted changes."
if [[ "$tagged" != "--tagged" ]]; then
    upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)" || fail "The branch has no upstream; push it first."
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse "$upstream")" ]] || fail "The branch isn't pushed (HEAD differs from $upstream)."
fi
ok "The working tree is clean"

# 2. One MARKETING_VERSION, three numbers, equal to the tag's.
setting() { grep -E "^[[:space:]]*$1 = " "$project" | sed -E "s/.*= \"?([^\";]*)\"?;/\1/"; }
marketing="$(setting MARKETING_VERSION | sort -u)"
[[ "$(setting MARKETING_VERSION | wc -l | tr -d ' ')" == 4 ]] || fail "Expected MARKETING_VERSION in 4 configurations."
[[ "$(echo "$marketing" | wc -l | tr -d ' ')" == 1 ]] || fail "MARKETING_VERSION differs between configurations: $(echo $marketing)"
[[ "$marketing" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "MARKETING_VERSION $marketing isn't three numbers."
[[ "$marketing" == "$version" ]] || fail "MARKETING_VERSION is $marketing but the tag says $version."
ok "MARKETING_VERSION is $marketing in all four configurations"

# 3. One CURRENT_PROJECT_VERSION, a whole number.
build="$(setting CURRENT_PROJECT_VERSION | sort -u)"
[[ "$(setting CURRENT_PROJECT_VERSION | wc -l | tr -d ' ')" == 4 ]] || fail "Expected CURRENT_PROJECT_VERSION in 4 configurations."
[[ "$(echo "$build" | wc -l | tr -d ' ')" == 1 ]] || fail "CURRENT_PROJECT_VERSION differs between configurations: $(echo $build)"
[[ "$build" =~ ^[0-9]+$ ]] || fail "CURRENT_PROJECT_VERSION $build isn't a whole number."

# Both must be higher than the latest release before this one.
previous="$(git tag --list 'v*' --sort=-v:refname | grep -vx "$tag" | head -1 || true)"
if [[ -n "$previous" ]]; then
    previous_version="${previous#v}"
    previous_version="${previous_version%%-*}"
    lowest="$(printf '%s\n%s\n' "$previous_version" "$version" | sort -V | head -1)"
    if [[ "$version" == "$previous_version" ]]; then
        # Only a pre-release can be followed by the same version (1.2.0-rc.1, then 1.2.0).
        [[ "$previous" == *-* ]] || fail "$version was already released as $previous."
    else
        [[ "$lowest" == "$previous_version" ]] || fail "$version isn't higher than the latest release, $previous."
    fi
    previous_build="$(git show "$previous:Nab.xcodeproj/project.pbxproj" | grep -m1 -E '^[[:space:]]*CURRENT_PROJECT_VERSION = ' | sed -E 's/.*= ([0-9]+);/\1/')"
    (( build > previous_build )) || fail "CURRENT_PROJECT_VERSION $build isn't higher than $previous's $previous_build."
    ok "Version and build $build are higher than $previous ($previous_version, build $previous_build)"
else
    ok "This is the first release (build $build)"
fi

# 4. The tag: new before tagging, on HEAD in CI. Never an existing GitHub release.
if [[ "$tagged" == "--tagged" ]]; then
    tagged_commit="$(git rev-parse -q --verify "refs/tags/$tag^{commit}" || true)"
    [[ "$tagged_commit" == "$(git rev-parse HEAD)" ]] || fail "$tag doesn't point at HEAD."
else
    ! git rev-parse -q --verify "refs/tags/$tag" > /dev/null || fail "The tag $tag already exists."
fi
if command -v gh > /dev/null && gh release view "$tag" > /dev/null 2>&1; then
    fail "A GitHub release named $tag already exists."
fi
ok "$tag is new"
