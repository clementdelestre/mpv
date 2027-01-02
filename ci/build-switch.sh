#!/bin/bash
# Static libmpv and an https libavformat for the Nintendo Switch: ci/build-switch.sh <dir>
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

# devkitPro's ffmpeg has http and tls but not https, and its TLS never checks the host name:
# its package is built again, libavformat only.
version=7.1
recipe=https://raw.githubusercontent.com/devkitPro/pacman-packages/5cf3a4da7665a04032565a3e788656cb485dd279/switch/ffmpeg
(
    cd "$work"
    curl -fsSLO "https://ffmpeg.org/releases/ffmpeg-$version.tar.xz"
    curl -fsSLO "$recipe/ffmpeg-$version.patch"
    curl -fsSLO "$recipe/tls.patch"
    sha256sum -c --quiet <<SUMS
40973d44970dbc83ef302b0609f2e74982be2d85916dd2ee7472d30678a7abe6  ffmpeg-$version.tar.xz
1792380b992e3554a4abcddf0d7b395bfd8c118ac7c6e38c8f2fb0d39753a390  ffmpeg-$version.patch
57ea7ec8ed26d13d3172d0fd589b7883d22f0c180d50b7434fcc73fb2b3ab7d7  tls.patch
SUMS
    tar -xf "ffmpeg-$version.tar.xz"
)
for p in "$work/ffmpeg-$version.patch" "$work/tls.patch" "$PWD/ci/switch-ffmpeg-tls.patch"; do
    patch -d "$work/ffmpeg-$version" -Np1 -s -i "$p"
done
(
    cd "$work/ffmpeg-$version"
    flags='-D__SWITCH__ -D_GNU_SOURCE -O2 -march=armv8-a -mtune=cortex-a57 -mtp=soft -fPIC -ftls-model=local-exec'
    # The PKGBUILD's own options, plus https, crypto, data and hls.
    ./configure --prefix="$PORTLIBS_PREFIX" --enable-gpl --disable-shared --enable-static \
        --cross-prefix=aarch64-none-elf- --enable-cross-compile \
        --arch=aarch64 --cpu=cortex-a57 --target-os=horizon --enable-pic \
        --extra-cflags="$flags" --extra-cxxflags="$flags" \
        --extra-ldflags="-fPIE -L$PORTLIBS_PREFIX/lib -L$DEVKITPRO/libnx/lib" \
        --disable-runtime-cpudetect --disable-programs --disable-debug --disable-doc \
        --disable-autodetect --enable-asm --enable-neon \
        --disable-avdevice --disable-encoders --disable-muxers \
        --enable-swscale --enable-swresample --enable-network \
        --disable-protocols \
        --enable-protocol=file,http,https,ftp,tcp,udp,rtmp,tls,httpproxy,crypto,data,hls \
        --enable-zlib --enable-bzlib --enable-libass --enable-libfreetype --enable-libfribidi \
        --enable-libdav1d --enable-libnx --enable-nvtegra > /dev/null
    make -s -j"$(nproc)" libavformat/libavformat.a
)

rm -rf "$out/lib" "$out/include" "$out/link.txt"
mkdir -p "$out/lib" "$out/include/mpv"
cp "$work/dest/lib/libmpv.a" "$work/dest/lib/libplacebo.a" \
    "$work/ffmpeg-$version/libavformat/libavformat.a" "$out/lib/"
cp "$work/dest/include/mpv/"*.h "$out/include/mpv/"
deps=$(PKG_CONFIG_LIBDIR="$work/dest/lib/pkgconfig:$PORTLIBS_PREFIX/lib/pkgconfig" \
    pkg-config --define-prefix --static --libs-only-l mpv)
# Static link order: pkg-config puts -lnx too early, and the GL stack needs libstdc++.
gl="-lEGL -lGLESv2 -lglapi -ldrm_nouveau -lstdc++ -lm -lnx"
{
    printf '%s\n' $deps | grep -vxF -f <(printf '%s\n' $gl) | tac | awk '!seen[$0]++' | tac
    printf '%s\n' $gl
} > "$out/link.txt"

# The image ships its own libmpv.a, libplacebo.a and libavformat.a: ours must come first.
cat > "$work/main.c" <<'C'
#include <mpv/render.h>
int main(void) { return !mpv_create() + !(void *)mpv_render_context_create; }
C
aarch64-none-elf-gcc $ARCH -specs="$DEVKITPRO/libnx/switch.specs" -I"$out/include" \
    "$work/main.c" -o "$work/main.elf" -L"$out/lib" $LDFLAGS $(cat "$out/link.txt")
echo "Wrote $out"
