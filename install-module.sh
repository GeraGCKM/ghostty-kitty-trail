#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
upstream="$(cd "${1:?Pass the path to the Ghostty source}" && pwd)"
platform="${2:-}"
if [[ -z "$platform" ]]; then
    case "$(uname -s)" in
        Darwin) platform=macos ;;
        Linux|FreeBSD) platform=gtk ;;
    esac
fi

case "$platform" in
    macos)
        patch=integration-macos.patch
        module=CursorTrailView.swift
        destination=macos/Sources/Features/Terminal/CursorTrailView.swift
        if ! grep -q 'PBXFileSystemSynchronizedRootGroup.*Sources' "$upstream/macos/Ghostty.xcodeproj/project.pbxproj"; then
            echo 'Ghostty changed how the Xcode project discovers Swift sources.' >&2
            exit 1
        fi
        ;;
    gtk)
        patch=integration-gtk.patch
        module=CursorTrailGtk.zig
        destination=src/apprt/gtk/CursorTrailGtk.zig
        ;;
    *) echo 'Pass macos or gtk as the second argument.' >&2; exit 1 ;;
esac

if [[ -e "$upstream/.git" ]]; then
    git -C "$upstream" describe --tags --exact-match HEAD
    if ! git -C "$upstream" diff --quiet HEAD; then
        echo 'Pass an unmodified Ghostty release checkout.' >&2
        exit 1
    fi
else
    if [[ ! -f "$upstream/VERSION" || ! -f "$upstream/build.zig.zon" ]]; then
        echo 'Pass a Ghostty release checkout or an extracted official source archive.' >&2
        exit 1
    fi
    # The signed archive may be extracted inside the module checkout.
    export GIT_CEILING_DIRECTORIES="$(dirname "$upstream")"
fi

patches=()
destinations=(src/renderer/CursorTrail.zig src/config/CursorTrail.zig "$destination")
modules=(animation.zig config.zig "$module")
for path in "${destinations[@]}"; do
    if [[ -e "$upstream/$path" || -L "$upstream/$path" || ! -d "$upstream/${path%/*}" ]]; then
        echo "Unexpected module destination $path. Review the upstream source layout." >&2
        exit 1
    fi
done

for patch in integration.patch "$patch"; do
    if ! git -C "$upstream" apply --check --whitespace=error "$root/$patch"; then
        echo "Ghostty changed a point of integration in $patch. Adapt the failing hunk shown above." >&2
        exit 1
    fi
    patches+=("$root/$patch")
done
git -C "$upstream" apply --whitespace=error "${patches[@]}"
for index in "${!modules[@]}"; do
    install -m 0644 "$root/modules/${modules[index]}" "$upstream/${destinations[index]}"
done
