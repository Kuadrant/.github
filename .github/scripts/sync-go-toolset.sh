#!/usr/bin/env bash
# Bump a repository's Go version to the given patch release of the tracked
# minor, the way Kuadrant repos pin Go:
#   - `go X.Y.Z` directive in every go.mod (vendor/ excluded)
#   - `goX.Y.Z` / `goX.Y.Z+auto` (GOTOOLCHAIN values) in .github/workflows
# Dockerfiles use ubi9/go-toolset:X.Y with GOTOOLCHAIN=local and carry no
# patch version, so they need no change.
#
# Only lines already on the same minor are touched, and only upwards: modules
# on other minors (e.g. test servers) and newer patches are left alone.
#
# usage: sync-go-toolset.sh <repo-dir> <target-version, e.g. 1.27.4>
set -euo pipefail

dir=${1:?repo dir}
target=${2:?target version}
if ! [[ $target =~ ^([0-9]+\.[0-9]+)\.([0-9]+)$ ]]; then
  echo "invalid target version: $target" >&2
  exit 2
fi
minor=${BASH_REMATCH[1]}
tpatch=${BASH_REMATCH[2]}
export minor tpatch target

# Guard: only repos that build with the image's Go (GOTOOLCHAIN=local). A
# Dockerfile that still pins a toolchain, in any form (GOTOOLCHAIN=goX.Y.Z,
# GOTOOLCHAIN="goX.Y.Z" or the legacy ENV GOTOOLCHAIN goX.Y.Z), would conflict
# with a bumped go.mod (the build fails with "go.mod requires go >= ..."), so
# skip the repo.
pinned=$(grep -rlE --include='Dockerfile*' --include='Containerfile*' \
  "GOTOOLCHAIN(=|[[:space:]]+)[\"']?go[0-9]" "$dir" --exclude-dir=.git 2>/dev/null || true)
if [[ -n $pinned ]]; then
  echo "SKIP: Dockerfile(s) still pin GOTOOLCHAIN=goX.Y.Z (expected GOTOOLCHAIN=local):" >&2
  echo "$pinned" | sed "s#^$dir/#  #" >&2
  exit 0
fi

# Guard: the go-toolset builder must float on its minor tag (e.g.
# ubi9/go-toolset:1.27). A patch tag (go-toolset:1.27.3) or a digest pins an
# older Go than the target, which GOTOOLCHAIN=local cannot exceed.
imgpinned=$(grep -rlE --include='Dockerfile*' --include='Containerfile*' \
  'go-toolset:[0-9]+\.[0-9]+\.[0-9]+|go-toolset(:[^[:space:]@]*)?@sha256:' "$dir" --exclude-dir=.git 2>/dev/null || true)
if [[ -n $imgpinned ]]; then
  echo "SKIP: Dockerfile(s) pin the go-toolset image to a patch tag or digest (expected go-toolset:<minor>):" >&2
  echo "$imgpinned" | sed "s#^$dir/#  #" >&2
  exit 0
fi

while IFS= read -r -d '' f; do
  perl -i -pe '
    if (/^go (\d+\.\d+)\.(\d+)$/ && $1 eq $ENV{minor} && $2 < $ENV{tpatch}) {
      print STDERR "  $ARGV: go $1.$2 -> go $ENV{target}\n";
      $_ = "go $ENV{target}\n";
    }' "$f"
done < <(find "$dir" -name go.mod -not -path '*/vendor/*' -not -path '*/.git/*' -print0)

if [[ -d $dir/.github/workflows ]]; then
  while IFS= read -r -d '' f; do
    perl -i -pe '
      s{\bgo(\d+\.\d+)\.(\d+)\b}{
        ($1 eq $ENV{minor} && $2 < $ENV{tpatch}) ? "go$ENV{target}" : $&
      }ge' "$f"
  done < <(find "$dir/.github/workflows" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0)
fi

git -C "$dir" status --short
