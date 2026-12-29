#!/usr/bin/env bash
# Records the messages a tab of a released version has for the server, for the replays in
# test/released_messages_test.exs. See recordings/README.md.
#
#   record_releases.sh
#     Records every release since v0.13.0, the first one with the data layer, that has no file in
#     recordings/.
#
#   record_releases.sh <tag>...
#     Records the given releases, and overwrites the files they have.
#
# Each release runs test/recorder_test.exs in a copy of its own code, so on its own library. Needs
# what the cluster tests need, and the network. Takes a few minutes per release.

set -euo pipefail

first_tag="v0.13.0"

cluster="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$cluster/../.." && pwd)"

if [ $# -gt 0 ]; then
  tags=("$@")
else
  tags=()

  # Assignments of their own, so that a failure stops the script.
  all_tags="$(git -C "$repo" tag --list "v*" --sort=v:refname)"
  releases="$(sed -n "/^$first_tag\$/,\$p" <<< "$all_tags")"

  if [ -z "$releases" ]; then
    echo "The repo has no $first_tag tag, run git fetch --tags first" >&2
    exit 1
  fi

  while read -r tag; do
    [ -e "$cluster/recordings/$tag.json" ] || tags+=("$tag")
  done <<< "$releases"
fi

if [ ${#tags[@]} -eq 0 ]; then
  echo "Every release has a recording"
  exit
fi

# The releases' mix.exs files take Hologram from the first instead of from the release's own code, and
# the second would sign the recorded tokens with a key the replays don't have.
unset HOLOGRAM_GIT SECRET_KEY_BASE

# An assignment of its own, so that a failed mktemp stops the script. Inside the cd below it would
# leave the caller's folder as the one the trap deletes.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The folder's real path, since the default one is behind a symlink on macOS.
work="$(cd "$work" && pwd -P)"

record() {
  local tag="$1"
  local release="$work/$tag"

  mkdir "$release"
  git -C "$repo" archive "$tag" | tar -x -C "$release"
  cd "$release/test/cluster"

  # Always the current ones, so that a fix to the recorder reaches every release.
  cp "$cluster/test/recorder_test.exs" test/
  cp "$cluster/test/support/recording_helpers.ex" test/support/

  # The release's own calls the recording helpers replaced above, so it may not compile with them.
  # The recorder doesn't need it.
  rm -f test/support/replay_helpers.ex

  # Only where the release has none, since its own model is part of what is recorded.
  local file
  for file in app/entities/parcel.ex app/migrations/20261205140000000.ex app/pages/recording_page.ex; do
    [ -e "$file" ] || cp "$cluster/$file" "$file"
  done

  # Up to v0.13.3 the app pins a commit of Hologram from before the release.
  perl -0pi -e 's/\{:hologram,\s+git: "[^"]+",\s+ref: "[^"]+"\}/{:hologram, path: "..\/.."}/' mix.exs

  # Up to v0.13.4 the peers sign tokens with a key of their own. The replays' peers have the app's
  # configured one, and refuse a token signed with another.
  perl -0pi -e 's/~c"test_secret_key_base[^"]*"/String.to_charlist(Hologram.secret_key_base())/' \
    test/support/cluster.ex

  mix deps.get
  HOLOGRAM_START=1 MIX_ENV=test RECORDING="$work/$tag.json" mix test test/recorder_test.exs

  mv "$work/$tag.json" "$cluster/recordings/$tag.json"
}

for tag in "${tags[@]}"; do
  log="$(mktemp)"
  echo "Recording $tag, log: $log"

  # A process of its own rather than a function call in the condition, which would turn off set -e
  # in the function.
  set +e
  (set -e; record "$tag") > "$log" 2>&1
  status=$?
  set -e

  if [ "$status" -ne 0 ]; then
    echo "Recording $tag failed, see $log" >&2
    exit 1
  fi

  rm -rf "$log" "${work:?}/$tag"
done
