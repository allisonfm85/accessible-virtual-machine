#!/bin/bash
# Rebuilds GStreamer's Mac sound plugin so a one-channel microphone reaches
# both ears. See README.md. The sysroot's copy is replaced only if every
# check passes, and it's backed up first.
set -u
SYS="${AVM_SYSROOT:-$HOME/Developer/sysroot-macos-arm64/sysroot-macOS-arm64}"
WORK="$HOME/Developer/avm-gst-fix"
SRC="$WORK/gst-plugins-good-1.19.1"
FILE="$SRC/sys/osxaudio/gstosxcoreaudio.c"
OUT="$SRC/build/sys/osxaudio/libgstosxaudio.a"
LIB="$SYS/lib/gstreamer-1.0/libgstosxaudio.a"
BACKUP="$HOME/Developer/AVM-dist/backups-microphone"
LOG="$WORK/build-mono.log"
OLD='      if (channels == 1) {'
NEW='      if (channels == 1 \&\& !core_audio->is_src) {'
FIXED='      if (channels == 1 && !core_audio->is_src) {'

stop() {
    echo "STOPPED: $1"
    [ -s "$LOG" ] && { echo "--- last lines of the log:"; tail -15 "$LOG"; }
    echo "The sysroot was not changed."
    exit 1
}
minos() { otool -l "$1" | awk '/minos/{print $2}' | sort -u | tr '\n' ' ' | sed 's/ $//'; }
defined()   { nm -gU "$1" 2>/dev/null | awk 'NF==3{print $3}' | sort -u; }
undefined() { nm -gu "$1" 2>/dev/null | awk 'NF==2{print $2} NF==1&&/^_/{print $1}' | sort -u; }

[ -f "$FILE" ] || stop "the plugin's source isn't at $FILE"
[ -f "$SRC/build/build.ninja" ] || stop "the plugin's build folder is missing"
[ -f "$LIB" ] || stop "the sysroot has no libgstosxaudio.a"
: > "$LOG"
mkdir -p "$BACKUP" || stop "could not make the backup folder"
# The deadlock fix from July 2026 has to be in the source, or this build would undo it.
grep -q "io_proc_dropping" "$FILE" "$SRC"/sys/osxaudio/*.[ch] || stop "the source doesn't have the July deadlock fix"
grep -q "gst_core_audio_render_notify" "$SRC"/sys/osxaudio/*.[ch] && stop "the source still has the code the July deadlock fix removed"

if [ "$(grep -cxF "$FIXED" "$FILE")" = 1 ]; then
    echo "The source already has the microphone change."
elif [ "$(grep -cxF "$OLD" "$FILE")" = 1 ]; then
    cp -p "$FILE" "$BACKUP/gstosxcoreaudio.c.before-mono" || stop "could not back up the source"
    sed -i.tmp "s/^$OLD\$/$NEW/" "$FILE" && rm -f "$FILE.tmp"
    [ "$(grep -cxF "$FIXED" "$FILE")" = 1 ] || stop "could not make the change in the source"
else
    stop "the source isn't what this script expects"
fi

NINJA="$(command -v ninja || true)"
[ -n "$NINJA" ] || NINJA="$HOME/Developer/avm-spice-server-fix/tools/bin/ninja"
[ -x "$NINJA" ] || stop "ninja isn't installed"
MIN="$(minos "$LIB")"
case "$MIN" in ""|*" "*) unset MACOSX_DEPLOYMENT_TARGET;; *) export MACOSX_DEPLOYMENT_TARGET="$MIN";; esac
echo "Building."
"$NINJA" -C "$SRC/build" sys/osxaudio/libgstosxaudio.a >>"$LOG" 2>&1 || stop "the build failed"
[ -f "$OUT" ] && [ ! "$FILE" -nt "$OUT" ] || stop "the plugin wasn't rebuilt"

echo "Checking the new plugin against the one AVM uses now."
problems=""
problem() { problems="$problems
- $1"; }
undefined "$OUT" | grep -q "gst_core_audio_render_notify" && problem "the July deadlock fix is missing"
[ -n "$(defined "$OUT")" ] || problem "it's empty"
d="$(diff <(defined "$LIB") <(defined "$OUT") | grep '^[<>]')"; [ -z "$d" ] || problem "its functions differ: $(echo $d)"
u="$(comm -13 <(undefined "$LIB") <(undefined "$OUT"))"; [ -z "$u" ] || problem "it needs things the current one doesn't: $(echo $u)"
[ "$(minos "$OUT")" = "$MIN" ] || problem "it's for macOS $(minos "$OUT"), and the current one is for $MIN"
if [ -n "$problems" ]; then
    echo "STOPPED: the new plugin doesn't match:$problems"
    echo "The sysroot was not changed."
    exit 1
fi

[ -e "$BACKUP/libgstosxaudio.a.before-mono" ] || cp -p "$LIB" "$BACKUP/libgstosxaudio.a.before-mono" || stop "could not back up the current plugin"
if ! cp "$OUT" "$LIB" || ! cmp -s "$OUT" "$LIB"; then
    echo "STOPPED: the copy failed. The previous plugin is in $BACKUP"
    exit 1
fi
touch "$LIB"
echo "Sound plugin fixed and in place, for macOS $MIN and later."
