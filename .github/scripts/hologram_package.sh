#!/usr/bin/env bash
# Unpacks the Hex package of the checked out Hologram and makes it a git repo, so a test app job
# uses Hologram the way a deployed app does: only the files the package lists, from the app's deps
# folder. A path dep would count as code being edited, which no app with Hologram from Hex has.
#
#   hologram_package.sh
#     Run before the steps that restore the caches or run Mix in a test app. Unpacks the package
#     to $RUNNER_TEMP/hologram, commits it there, and writes two variables for the next steps to
#     $GITHUB_ENV:
#       HOLOGRAM_GIT - the repo's URL, which the test apps' mix.exs files read
#       HOLOGRAM_PACKAGE_HASH - the commit's id, for the cache keys

set -euo pipefail

package="$RUNNER_TEMP/hologram"

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# Unpacking over an existing folder keeps the files the library no longer has.
rm -rf "$package"

mix hex.build --unpack -o "$package"

cd "$package"

# Everything that goes into the commit's id besides the files is fixed, so the same package always
# gives the same id. Ignoring the machine's git config also turns off its signing, hooks and line
# ending conversion.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Hologram CI"
export GIT_AUTHOR_EMAIL="ci@localhost"
export GIT_AUTHOR_DATE="2000-01-01T00:00:00Z"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME"
export GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"

git init --quiet --initial-branch=main --template=
# All files are committed as not executable, whatever modes they were unpacked with.
git config core.fileMode false
# Forced, so a .gitignore can't leave out a file the package lists.
git add --all --force
git commit --quiet --message="Hologram package"

hash="$(git rev-parse HEAD)"

{
  echo "HOLOGRAM_GIT=file://$package"
  echo "HOLOGRAM_PACKAGE_HASH=$hash"
} >> "$GITHUB_ENV"
