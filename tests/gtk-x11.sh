#!/usr/bin/env bash
# Run inside a fresh Xvfb and D-Bus session. Requires openbox, xdotool,
# ImageMagick's import or magick, and Python 3.
set -euo pipefail
ghostty="$(realpath "${1:?Pass the installed bin/ghostty}")"
work="$(mktemp -d)"
wm=
app=
cleanup() {
    status=$?
    trap - EXIT
    if (( status != 0 )) && [[ -f "$work/ghostty.log" ]]; then
        cat "$work/ghostty.log" >&2
    fi
    if [[ -n "$app" ]]; then kill "$app" 2>/dev/null || true; fi
    if [[ -n "$wm" ]]; then kill "$wm" 2>/dev/null || true; fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT

export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1 GTK_A11Y=none
export XDG_CONFIG_HOME="$work/xdg-config"
mkdir -p "$XDG_CONFIG_HOME"
if command -v magick >/dev/null; then
    capture=(magick import)
else
    capture=(import)
fi
openbox > "$work/openbox.log" 2>&1 &
wm=$!

cat > "$work/terminal.sh" <<'BASH'
#!/usr/bin/env bash
set -eu
cd "$1"
printf '\033[?25h\033[2 q\033[3;3H'
touch ready
wait_for() {
    while [[ ! -e "$1" ]]; do sleep 0.01; done
}
wait_for short
printf '\033[3;4H'
wait_for diagonal
printf '\033[15;55H'
wait_for horizontal
printf '\033[6 q\033[15;3H'
wait_for vertical
printf '\033[4 q\033[2;3H'
exec sleep 60
BASH

pixel_count() {
    "${capture[@]}" -window "$window" -depth 8 ppm:- | python3 -c '
import sys

stream = sys.stdin.buffer
assert stream.readline().strip() == b"P6"
header = []
while len(header) < 3:
    line = stream.readline()
    assert line, "truncated PPM header"
    header.extend(line.split(b"#", 1)[0].split())
width, height, depth = map(int, header)
pixels = stream.read()
assert depth == 255 and len(pixels) == width * height * 3
print(sum(r > 170 and g < 80 and b > 170 for r, g, b in zip(pixels[0::3], pixels[1::3], pixels[2::3])))
'
}

for hold in 1 0; do
    rm -f "$work/"{ready,short,diagonal,horizontal,vertical}
    cat > "$work/config.ghostty" <<CONF
title = Ghostty Cursor Trail Test
window-decoration = none
window-width = 80
window-height = 24
background = #181818
foreground = #eeeeee
cursor-color = #eeeeee
cursor-style-blink = false
shell-integration = none
cursor_trail = $hold
cursor_trail_decay = 1 2
cursor_trail_color = #ff00ff
CONF
    "$ghostty" --gtk-single-instance=false --config-default-files=false \
        --config-file="$work/config.ghostty" -e bash "$work/terminal.sh" "$work" \
        > "$work/ghostty.log" 2>&1 &
    app=$!

    window="$(timeout 20 xdotool search --sync --onlyvisible --name 'Ghostty Cursor Trail Test' | sed -n '1p')"
    xdotool windowactivate --sync "$window"
    for ((i = 0; i < 200; i++)); do
        [[ -e "$work/ready" ]] && break
        sleep 0.02
    done
    test -e "$work/ready"
    # Give the focused renderer time to publish the initial sample.
    sleep 0.65
    test "$(pixel_count)" -eq 0

    moves=(short diagonal)
    if (( hold != 0 )); then moves+=(horizontal vertical); fi
    for move in "${moves[@]}"; do
        touch "$work/$move"
        max_pixels=0
        for ((i = 0; i < 8; i++)); do
            pixels="$(pixel_count)"
            if (( pixels > max_pixels )); then max_pixels="$pixels"; fi
            sleep 0.03
        done
        if (( hold != 0 )) && [[ "$move" != short ]]; then
            if (( max_pixels < 30 )); then
                echo "No visible trail after the $move jump ($max_pixels magenta pixels)" >&2
                exit 1
            fi
            sleep 3
        else
            test "$max_pixels" -eq 0
        fi

        test "$(pixel_count)" -eq 0
        printf 'cursor_trail=%s %s peak pixels=%s, settled=0\n' "$hold" "$move" "$max_pixels"
    done
    kill "$app"
    wait "$app" || true
    app=
done
