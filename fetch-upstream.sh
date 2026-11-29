#!/usr/bin/env bash
set -euo pipefail

tag="${1:?Pass a Ghostty tag such as v1.4.0}"
destination="${2:?Pass a new destination directory}"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
if [[ -e "$destination" || -L "$destination" ]]; then
    echo "Destination already exists: $destination" >&2
    exit 1
fi

tmp="$(mktemp -d "$(dirname "$destination")/.ghostty-source.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
version="${tag#v}"
url="https://release.files.ghostty.org/$version/ghostty-$version.tar.gz"
archive="$tmp/source.tar.gz"
curl --fail --silent --show-error --location --retry 3 --output "$archive" "$url"
curl --fail --silent --show-error --location --retry 3 --output "$archive.minisig" "$url.minisig"
minisign -Vm "$archive" -P 'RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV'
mkdir "$tmp/source"
tar -xzf "$archive" -C "$tmp/source" --strip-components=1
test "$(cat "$tmp/source/VERSION")" = "$version"
mv -- "$tmp/source" "$destination"
