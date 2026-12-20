#!/usr/bin/env bash
# Unpacks the Hex package of the checked out Hologram, so a test app job uses Hologram the way
# a deployed app does: only the files the package lists, from a folder outside the checkout.
#
#   hologram_package.sh
#     Run before the steps that restore the caches or run Mix in a test app. Unpacks the package
#     to $RUNNER_TEMP/hologram and writes two variables for the next steps to $GITHUB_ENV:
#       HOLOGRAM_PATH - the unpacked package's folder, which the test apps' mix.exs files read
#       HOLOGRAM_PACKAGE_HASH - a hash of the package's files, for the cache keys

set -euo pipefail

# Byte-wise sorting, so the hash doesn't depend on the machine's locale.
export LC_ALL=C

package="$RUNNER_TEMP/hologram"

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

# Unpacking over an existing folder keeps the files the library no longer has.
rm -rf "$package"

mix hex.build --unpack -o "$package"

# Relative paths, so the hash doesn't depend on where the package is unpacked.
hash="$(cd "$package" && find . -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum | cut -d ' ' -f 1)"

{
  echo "HOLOGRAM_PATH=$package"
  echo "HOLOGRAM_PACKAGE_HASH=$hash"
} >> "$GITHUB_ENV"
