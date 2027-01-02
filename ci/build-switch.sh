#!/bin/bash
# Static libmpv for the Nintendo Switch: ci/build-switch.sh <dir>
# Run inside devkitpro/devkita64 pinned at the digest in .github/workflows/switch.yml.
set -euo pipefail

if [ $# -ne 1 ]; then
    echo "usage: $0 <dir>" >&2
    exit 2
fi
mkdir -p "$1"
out=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

source "$DEVKITPRO/switchvars.sh"
export PATH="$DEVKITPRO/devkitA64/bin:$DEVKITPRO/tools/bin:$PATH"

fetch() { # <url> <commit> <dir>
    [ -d "$3/.git" ] || git init -q "$3"
    git -C "$3" fetch -q --depth 1 "$1" "$2"
    git -C "$3" checkout -q FETCH_HEAD
}

# The image has no meson, and its libplacebo is older than mpv requires.
fetch https://github.com/mesonbuild/meson.git 15a8b54956d32c105b2e9463a98e069604d61577 "$work/meson"
placebo=subprojects/libplacebo
fetch https://code.videolan.org/videolan/libplacebo.git 275f7dea27924cdd34ab2e6c20e448b6bc4fab65 "$placebo"
git -C "$placebo" submodule update -q --init --depth 1 3rdparty/jinja 3rdparty/markupsafe \
    3rdparty/Vulkan-Headers

"$DEVKITPRO/meson-toolchain.sh" switch > "$work/cross.txt"
python3 "$work/meson/meson.py" setup "$work/build" \
    --cross-file="$work/cross.txt" --buildtype=plain --default-library=static \
    --prefix=/ --libdir=lib --force-fallback-for=libplacebo \
    -Dlibmpv=true -Dcplayer=false -Dtests=false -Dgpl=true \
    -Dplain-gl=enabled -Dhos-audio=enabled -Dlua=disabled -Diconv=disabled \
    -Dsdl2-audio=disabled -Dsdl2-video=disabled -Dsdl2-gamepad=disabled \
    -Dlibplacebo:demos=false -Dlibplacebo:tests=false \
    -Dlibplacebo:opengl=disabled -Dlibplacebo:gl-proc-addr=disabled \
    -Dlibplacebo:vulkan=disabled -Dlibplacebo:d3d11=disabled \
    -Dlibplacebo:glslang=disabled -Dlibplacebo:shaderc=disabled \
    -Dlibplacebo:lcms=disabled -Dlibplacebo:dovi=disabled \
    -Dlibplacebo:libdovi=disabled
ninja -C "$work/build"
DESTDIR="$work/dest" python3 "$work/meson/meson.py" install -C "$work/build" --no-rebuild

rm -rf "$out/lib" "$out/include" "$out/link.txt"
mkdir -p "$out/lib" "$out/include/mpv"
cp "$work/dest/lib/libmpv.a" "$work/dest/lib/libplacebo.a" "$out/lib/"
cp "$work/dest/include/mpv/"*.h "$out/include/mpv/"
deps=$(PKG_CONFIG_LIBDIR="$work/dest/lib/pkgconfig:$PORTLIBS_PREFIX/lib/pkgconfig" \
    pkg-config --define-prefix --static --libs-only-l mpv)
# Static link order: pkg-config puts -lnx too early, and the GL stack needs libstdc++.
gl="-lEGL -lGLESv2 -lglapi -ldrm_nouveau -lstdc++ -lm -lnx"
{
    printf '%s\n' $deps | grep -vxF -f <(printf '%s\n' $gl) | tac | awk '!seen[$0]++' | tac
    printf '%s\n' $gl
} > "$out/link.txt"

# The image ships older libmpv.a and libplacebo.a: ours must come first.
cat > "$work/main.c" <<'C'
#include <mpv/render.h>
int main(void) { return !mpv_create() + !(void *)mpv_render_context_create; }
C
aarch64-none-elf-gcc $ARCH -specs="$DEVKITPRO/libnx/switch.specs" -I"$out/include" \
    "$work/main.c" -o "$work/main.elf" -L"$out/lib" $LDFLAGS $(cat "$out/link.txt")
echo "Wrote $out"
