#!/bin/bash
# Rebuilds SPICE's server library with the microphone fix and puts it in the
# sysroot AVM builds from. See README.md. Nothing in the sysroot changes
# unless every check passes, and the original is backed up first.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SYS="${AVM_SYSROOT:-$HOME/Developer/sysroot-macos-arm64/sysroot-macOS-arm64}"
WORK="$HOME/Developer/avm-spice-server-fix"
BACKUP="$HOME/Developer/AVM-dist/backups-microphone"
LOG="$WORK/build.log"
URL="https://www.spice-space.org/download/releases/spice-server/spice-0.14.3.tar.bz2"
SHA="551d4be4a07667cf0543f3c895beb6da8a93ef5a9829f2ae47817be5e616a114"
SRC="$WORK/spice-0.14.3"
GOOD='memcpy(record_client->samples, data + (now << 2), size << 2);'
BAD='memcpy(record_client->samples, data + now, size << 2);'

stop() {
    echo "STOPPED: $1"
    [ -f "$LOG" ] && { echo "--- last lines of the log:"; grep -iE "error|not found|failed" "$LOG" | tail -12; echo "---"; tail -12 "$LOG"; }
    echo "The sysroot was not changed."
    exit 1
}
names() { otool -L "$1" | tail -n +3 | awk '{print $1}'; }
minos() { otool -l "$1" | awk '/minos/{print $2; exit}'; }
# The sysroot has symlinks such as libglib-2.0.dylib -> libglib-2.0.0.dylib,
# so libraries are compared by the real file's name.
real() {
    local b; b="$(basename "$1")"
    while [ -L "$SYS/lib/$b" ]; do b="$(basename "$(readlink "$SYS/lib/$b")")"; done
    echo "$b"
}
uuid()  { otool -l "$1" | awk '/uuid/{print $2; exit}'; }

mkdir -p "$WORK" "$BACKUP" && cd "$WORK" || stop "could not make $WORK"
rm -f "$LOG"
LIB="$SYS/lib/libspice-server.1.dylib"
[ -e "$LIB" ] || stop "no libspice-server.1.dylib in the sysroot"
if [ -L "$LIB" ]; then LIB="$SYS/lib/$(basename "$(readlink "$LIB")")"; fi
[ -f "$LIB" ] || stop "could not find the real library file"
REF="$BACKUP/$(basename "$LIB").sysroot-original"
[ -e "$REF" ] || cp -p "$LIB" "$REF" || stop "could not back up the original"
PC="$(command -v pkg-config || true)"
[ -n "$PC" ] || stop "pkg-config isn't installed"

echo "Getting the SPICE 0.14.3 source."
TAR="$WORK/spice-0.14.3.tar.bz2"
[ -s "$TAR" ] || curl -fL -sS -o "$TAR" "$URL" 2>>"$LOG" || { rm -f "$TAR"; stop "the download failed"; }
[ "$(shasum -a 256 "$TAR" | awk '{print $1}')" = "$SHA" ] || { rm -f "$TAR"; stop "the download doesn't match its fingerprint"; }
rm -rf "$SRC"; tar -xjf "$TAR" >>"$LOG" 2>&1 || stop "could not unpack the source"
cd "$SRC" || stop "the source folder is missing"
patch -p1 -N < "$HERE/spice-0.14.3.patch" >>"$LOG" 2>&1 || stop "the patches didn't apply"
[ "$(grep -cF "$GOOD" server/sound.c)" = 1 ] && [ "$(grep -cF "$BAD" server/sound.c)" = 0 ] || stop "the microphone fix isn't in the source"
# Old code, new compiler: a new warning must not stop the build.
find . -name meson.build -exec sed -i.orig -e "s/'-Werror',//" {} +

echo "Setting up the build tools."
/usr/bin/python3 -m venv "$WORK/tools" >>"$LOG" 2>&1 || stop "could not make the Python tools folder"
"$WORK/tools/bin/python3" -m pip install -q --disable-pip-version-check meson ninja six pyparsing >>"$LOG" 2>&1 || stop "could not install meson"
export PATH="$WORK/tools/bin:$PATH"
printf '#!/bin/sh\nexec "%s" --define-prefix "$@"\n' "$PC" > "$WORK/pkg-config-sysroot"
chmod +x "$WORK/pkg-config-sysroot"
export PKG_CONFIG="$WORK/pkg-config-sysroot"
export PKG_CONFIG_LIBDIR="$SYS/lib/pkgconfig:$SYS/share/pkgconfig"
unset PKG_CONFIG_PATH
MIN="$(minos "$REF")"; [ -n "$MIN" ] || MIN=13.0
export CFLAGS="-mmacosx-version-min=$MIN -I$SYS/include -Wno-error -Wno-incompatible-function-pointer-types -Wno-int-conversion"
export CXXFLAGS="-mmacosx-version-min=$MIN -I$SYS/include -Wno-error"
export LDFLAGS="-mmacosx-version-min=$MIN -L$SYS/lib -Wl,-headerpad_max_install_names"

echo "Building. This can take a few minutes."
meson setup out --buildtype=release -Dlz4=false -Dsasl=false >>"$LOG" 2>&1 || { cat out/meson-logs/meson-log.txt >>"$LOG" 2>/dev/null; stop "meson could not set up the build"; }
TARGET="$(ninja -C out -t targets all | sed -n 's/^\(server\/libspice-server\.[0-9.]*dylib\):.*/\1/p' | head -1)"
[ -n "$TARGET" ] || stop "could not find the library's build target"
ninja -C out "$TARGET" >>"$LOG" 2>&1 || stop "the build failed"
NEW="$WORK/$(basename "$LIB")"
cp -L "out/$TARGET" "$NEW" || stop "the built library is missing"

echo "Checking the new library against the original."
problems=""
problem() { problems="$problems
- $1"; }
ID="$(otool -D "$REF" | tail -1)"
install_name_tool -id "$ID" "$NEW" >>"$LOG" 2>&1 || stop "could not set the library's name"
for dep in $(names "$NEW"); do
    match=""
    for old in $(names "$REF"); do
        [ "$(real "$old")" = "$(real "$dep")" ] && match="$old"
    done
    [ -n "$match" ] || { problem "it needs $dep, which the original doesn't"; continue; }
    [ "$match" = "$dep" ] || install_name_tool -change "$dep" "$match" "$NEW" >>"$LOG" 2>&1 || stop "could not correct the path of $dep"
done
for rpath in $(otool -l "$NEW" | awk '/LC_RPATH/{f=1} f&&/ path /{print $2; f=0}'); do
    install_name_tool -delete_rpath "$rpath" "$NEW" >>"$LOG" 2>&1 || stop "could not remove the search path $rpath"
done
nm -gU "$REF" | awk '{print $NF}' | sort -u > exports-old.txt
nm -gU "$NEW" | awk '{print $NF}' | sort -u > exports-new.txt
missing="$(comm -23 exports-old.txt exports-new.txt)"
[ -z "$missing" ] || problem "functions are missing from it: $(echo $missing)"
nm -gu "$REF" | awk '{print $NF}' | sort -u > imports-old.txt
nm -gu "$NEW" | awk '{print $NF}' | sort -u > imports-new.txt
extra="$(comm -13 imports-old.txt imports-new.txt | grep -vxE '_bzero|_mem(set|cpy|move|cmp|set_pattern16)|___(memcpy|memmove|memset|snprintf|strcpy|strncpy|vsnprintf)_chk|___stack_chk_(fail|guard)')"
[ -z "$extra" ] || problem "it asks for things the original doesn't: $(echo $extra)"
[ "$(minos "$NEW")" = "$MIN" ] || problem "it's for macOS $(minos "$NEW"), not $MIN"
[ "$(otool -L "$NEW" | sed -n 2p | sed 's/.*(//')" = "$(otool -L "$REF" | sed -n 2p | sed 's/.*(//')" ] || problem "its version numbers differ"
if [ -n "$problems" ]; then
    echo "STOPPED: the new library doesn't match the original:$problems"
    echo "--- what the original needs:"; names "$REF"
    echo "The sysroot was not changed."
    exit 1
fi
codesign --force --sign - "$NEW" >>"$LOG" 2>&1 || stop "could not sign the new library"

cp "$NEW" "$LIB" || { echo "STOPPED: could not copy the library into the sysroot. The original is at $REF"; exit 1; }
[ "$(uuid "$LIB")" = "$(uuid "$NEW")" ] || { echo "STOPPED: the copy didn't match. The original is at $REF"; exit 1; }
echo "SPICE library fixed and in place, for macOS $MIN and later."
