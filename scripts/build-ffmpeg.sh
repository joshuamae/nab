#!/usr/bin/env bash
#
# build-ffmpeg.sh – builds the LGPL FFmpeg that Nab bundles.
#
# Builds static `ffmpeg` and `ffprobe` executables for macOS 15.0 and later from
# pinned, SHA-256-verified source releases. The external libraries are built from
# source as static libraries too:
#
#   dav1d   AV1 decoding                         BSD-2-Clause
#   libopus Opus encoding and decoding           BSD-3-Clause
#   libvpx  VP8/VP9 encoding and decoding        BSD-3-Clause + patent grant
#   LAME    MP3 encoding (libmp3lame)            LGPL-2.0-or-later
#
# and Apple's VideoToolbox (h264_videotoolbox, hevc_videotoolbox), AudioToolbox
# and Secure Transport (https input) are linked from the system.
#
# The result stays under the LGPL v2.1+: GPL, version 3 and nonfree parts are
# never enabled. The script fails if the built ffmpeg reports another license,
# links anything outside /usr/lib and /System/Library, or is missing a codec
# the app relies on.
#
# Output (another script copies these into the app; keep this layout):
#   build/tools/ffmpeg/ffmpeg
#   build/tools/ffmpeg/ffprobe
#   build/tools/licenses/FFmpeg/     license texts and SOURCES.txt
#
# Work files go in build/ffmpeg-work/: downloads/ holds the verified archives
# (reused on the next run), and there is one build folder per architecture.
#
# Build tools: Xcode or the Command Line Tools, meson, ninja, pkg-config
# (pkgconf) and, for x86_64, nasm. With Homebrew:
#
#   brew install nasm meson ninja pkgconf
#
# Tools kept somewhere else (for example build/ffmpeg-work/host-tools) can be
# added to PATH with --tools-prefix DIR or FFMPEG_TOOLS_PREFIX=DIR, which put
# DIR/bin first on PATH for this script only.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: scripts/build-ffmpeg.sh [options]

Builds static, LGPL ffmpeg and ffprobe into build/tools/ffmpeg/ and their
license texts into build/tools/licenses/FFmpeg/.

Options:
  --arch ARCH          arm64, x86_64 or universal (default: universal).
                       universal builds both and joins them with lipo.
  --clean              Delete build/ffmpeg-work (except host-tools/) first,
                       including the downloaded archives.
  --tools-prefix DIR   Put DIR/bin first on PATH (for meson, ninja,
                       pkg-config and nasm installed outside Homebrew).
                       Same as FFMPEG_TOOLS_PREFIX=DIR.
  --jobs N             Parallel compile jobs (default: number of CPUs).
  --check              Build nothing; check the existing output in
                       build/tools/ffmpeg for --arch and exit.
  --verbose            Print build output instead of writing it to logs.
  -h, --help           Show this help.
EOF
}

# ---------------------------------------------------------------------------
# Pinned sources. Each archive is downloaded from the first URL that works and
# must match its SHA-256 before it is unpacked; a mismatch stops the build.
#
# Cross-checks done when these were pinned (November 2026):
#   FFmpeg  GPG signature by the FFmpeg release key FCF986EA15E6E293A5644F10B4322F04D67658D8
#   dav1d   GPG signature by the VideoLAN release key 65F7C6B4206BD057A7EB73787180713BE58D1ADC
#           and the published .sha256 file
#   opus    the published SHA256SUMS.txt
#   all     the Homebrew formula for the same version
# ---------------------------------------------------------------------------

readonly DEPLOYMENT_TARGET=15.0

readonly FFMPEG_VERSION=9.0.3
readonly FFMPEG_ARCHIVE="ffmpeg-${FFMPEG_VERSION}.tar.xz"
readonly FFMPEG_SHA256=ca9648b3add91f598ae8fecdddc18d8e58adc210efff22fd14a3ed39664aa7da
readonly FFMPEG_URLS="https://ffmpeg.org/releases/${FFMPEG_ARCHIVE}"

readonly DAV1D_VERSION=1.5.5
readonly DAV1D_ARCHIVE="dav1d-${DAV1D_VERSION}.tar.xz"
readonly DAV1D_SHA256=ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e
readonly DAV1D_URLS="https://downloads.videolan.org/pub/videolan/dav1d/${DAV1D_VERSION}/${DAV1D_ARCHIVE}"

readonly OPUS_VERSION=1.6.1
readonly OPUS_ARCHIVE="opus-${OPUS_VERSION}.tar.gz"
readonly OPUS_SHA256=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
readonly OPUS_URLS="https://downloads.xiph.org/releases/opus/${OPUS_ARCHIVE} https://ftp.osuosl.org/pub/xiph/releases/opus/${OPUS_ARCHIVE}"

readonly LIBVPX_VERSION=1.17.0
readonly LIBVPX_ARCHIVE="libvpx-${LIBVPX_VERSION}.tar.gz"
readonly LIBVPX_SHA256=1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a
readonly LIBVPX_URLS="https://github.com/webmproject/libvpx/archive/refs/tags/v${LIBVPX_VERSION}.tar.gz"

readonly LAME_VERSION=4.0
readonly LAME_ARCHIVE="lame-${LAME_VERSION}.tar.gz"
readonly LAME_SHA256=3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb
readonly LAME_URLS="https://downloads.sourceforge.net/project/lame/lame/${LAME_VERSION}/${LAME_ARCHIVE}"

# Codecs and protocols the app relies on. The build fails without them.
readonly REQUIRED_ENCODERS="h264_videotoolbox hevc_videotoolbox aac aac_at libmp3lame libopus libvpx libvpx-vp9 flac alac mjpeg png mov_text srt webvtt ass"
readonly REQUIRED_DECODERS="libdav1d h264 hevc vp8 vp9 aac mp3 opus vorbis flac webp png mjpeg mov_text subrip webvtt ass"
readonly REQUIRED_MUXERS="mp4 ipod mov matroska webm mp3 opus ogg flac wav adts image2 ffmetadata srt webvtt ass"
readonly REQUIRED_DEMUXERS="hls mov matroska concat image2 webm_dash_manifest ffmetadata"
readonly REQUIRED_PROTOCOLS="https tls http file pipe crypto"

# ---------------------------------------------------------------------------
# Paths and options
# ---------------------------------------------------------------------------

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
ROOT="$(cd "$(dirname "$SCRIPT_PATH")/.." && pwd)"
readonly ROOT
readonly WORK="$ROOT/build/ffmpeg-work"
readonly DOWNLOADS="$WORK/downloads"
readonly OUT_BIN="$ROOT/build/tools/ffmpeg"
readonly OUT_LICENSES="$ROOT/build/tools/licenses/FFmpeg"
# Autotools and the compiler flags below cannot cope with spaces in paths.
[[ "$ROOT" != *[[:space:]]* ]] || { echo "error: the repository path must not contain spaces: $ROOT" >&2; exit 1; }

ARCH_OPTION=universal
CLEAN=0
CHECK_ONLY=0
VERBOSE=0
TOOLS_PREFIX="${FFMPEG_TOOLS_PREFIX:-}"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

log() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while (($# > 0)); do
    case "$1" in
        --arch) ARCH_OPTION="${2:-}"; shift 2 || die "--arch needs a value" ;;
        --arch=*) ARCH_OPTION="${1#*=}"; shift ;;
        --clean) CLEAN=1; shift ;;
        --check) CHECK_ONLY=1; shift ;;
        --verbose) VERBOSE=1; shift ;;
        --tools-prefix) TOOLS_PREFIX="${2:-}"; shift 2 || die "--tools-prefix needs a value" ;;
        --tools-prefix=*) TOOLS_PREFIX="${1#*=}"; shift ;;
        --jobs) JOBS="${2:-}"; shift 2 || die "--jobs needs a value" ;;
        --jobs=*) JOBS="${1#*=}"; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
done

case "$ARCH_OPTION" in
    arm64 | x86_64) ARCHS="$ARCH_OPTION" ;;
    universal) ARCHS="arm64 x86_64" ;;
    *) die "--arch must be arm64, x86_64 or universal (got '$ARCH_OPTION')" ;;
esac
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "--jobs must be a positive number (got '$JOBS')"

if [[ -n "$TOOLS_PREFIX" ]]; then
    [[ -d "$TOOLS_PREFIX/bin" ]] || die "tools prefix has no bin folder: $TOOLS_PREFIX/bin"
    TOOLS_PREFIX="$(cd "$TOOLS_PREFIX" && pwd)"
    PATH="$TOOLS_PREFIX/bin:$PATH"
fi

# The build must not pick up headers, libraries or flags from the environment
# (Homebrew, CI images), so everything is passed explicitly below.
unset CFLAGS CXXFLAGS CPPFLAGS OBJCFLAGS LDFLAGS ASFLAGS \
    CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH \
    PKG_CONFIG_PATH PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR \
    DYLD_LIBRARY_PATH DYLD_FALLBACK_LIBRARY_PATH \
    CC CXX OBJC LD AR AS NM RANLIB STRIP
export LC_ALL=C
export MACOSX_DEPLOYMENT_TARGET="$DEPLOYMENT_TARGET"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

# Runs a command with its output in a log file (or on screen with --verbose).
# On failure, shows the end of the log and stops.
run_logged() {
    local log_file="$1"
    shift
    if ((VERBOSE)); then
        (
            set -e
            "$@"
        )
        return
    fi
    local status=0
    set +e
    (
        set -e
        "$@"
    ) >"$log_file" 2>&1
    status=$?
    set -e
    if ((status != 0)); then
        tail -n 80 "$log_file" >&2
        die "step failed (exit $status); full log: $log_file"
    fi
}

check_build_tools() {
    local missing="" tool
    for tool in curl shasum tar make xcrun lipo otool codesign meson ninja; do
        command -v "$tool" >/dev/null 2>&1 || missing="$missing $tool"
    done
    if command -v pkg-config >/dev/null 2>&1; then
        PKG_CONFIG_TOOL=pkg-config
    elif command -v pkgconf >/dev/null 2>&1; then
        PKG_CONFIG_TOOL=pkgconf
    else
        missing="$missing pkg-config"
    fi
    case " $ARCHS " in
        *" x86_64 "*) command -v nasm >/dev/null 2>&1 || missing="$missing nasm" ;;
    esac
    if [[ -n "$missing" ]]; then
        cat >&2 <<EOF
error: missing build tools:$missing

Install them with Homebrew:
    brew install nasm meson ninja pkgconf
or put them in DIR/bin and pass --tools-prefix DIR (or set FFMPEG_TOOLS_PREFIX=DIR).
EOF
        exit 1
    fi
    xcrun --find clang >/dev/null 2>&1 || die "no C compiler: install Xcode or run 'xcode-select --install'"
    SDKROOT="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null)" || die "the macOS SDK was not found (xcrun --sdk macosx --show-sdk-path)"
    export SDKROOT
    # Use the Xcode toolchain's clang, ar, ranlib, strip and nm ahead of any others on PATH.
    PATH="$(dirname "$(xcrun --find clang)"):$PATH"
    export PATH PKG_CONFIG_TOOL
}

# fetch ARCHIVE SHA256 URL... – downloads ARCHIVE into downloads/ unless a copy
# with the right SHA-256 is already there.
fetch() {
    local archive="$1" expected="$2"
    shift 2
    local file="$DOWNLOADS/$archive" url actual
    mkdir -p "$DOWNLOADS"
    if [[ -f "$file" ]]; then
        if [[ "$(sha256_of "$file")" == "$expected" ]]; then
            log "Using verified download $archive"
            return
        fi
        warn "$archive does not match its pinned SHA-256; downloading it again"
        rm -f "$file"
    fi
    for url in "$@"; do
        log "Downloading $url"
        # Retrying on any error is safe: the SHA-256 check rejects a bad file.
        if curl --fail --location --silent --show-error \
            --retry 5 --retry-delay 3 --retry-all-errors \
            --connect-timeout 30 --output "$file.part" "$url"; then
            actual="$(sha256_of "$file.part")"
            if [[ "$actual" != "$expected" ]]; then
                rm -f "$file.part"
                die "SHA-256 mismatch for $archive from $url: expected $expected, got $actual"
            fi
            mv "$file.part" "$file"
            return
        fi
        rm -f "$file.part"
        warn "download failed: $url"
    done
    die "could not download $archive"
}

# unpack ARCHIVE SHA256 DEST – checks the archive again and unpacks it into a fresh DEST.
unpack() {
    local file="$DOWNLOADS/$1" expected="$2" dest="$3"
    [[ "$(sha256_of "$file")" == "$expected" ]] || die "$1 no longer matches its pinned SHA-256"
    rm -rf "$dest"
    mkdir -p "$dest"
    tar -xf "$file" -C "$dest" --strip-components 1
}

fetch_all() {
    # shellcheck disable=SC2086 # the URL lists are meant to split
    {
        fetch "$FFMPEG_ARCHIVE" "$FFMPEG_SHA256" $FFMPEG_URLS
        fetch "$DAV1D_ARCHIVE" "$DAV1D_SHA256" $DAV1D_URLS
        fetch "$OPUS_ARCHIVE" "$OPUS_SHA256" $OPUS_URLS
        fetch "$LIBVPX_ARCHIVE" "$LIBVPX_SHA256" $LIBVPX_URLS
        fetch "$LAME_ARCHIVE" "$LAME_SHA256" $LAME_URLS
    }
}

# ---------------------------------------------------------------------------
# Per-architecture builds. Each runs in a subshell with these set:
#   ARCH          arm64 or x86_64
#   ARCH_DIR      build/ffmpeg-work/ARCH
#   PREFIX        ARCH_DIR/prefix, where the static libraries are installed
#   ARCH_FLAGS    -arch ARCH -mmacosx-version-min=15.0
#   HOST_TRIPLE   the autotools --host for ARCH
# ---------------------------------------------------------------------------

set_arch_env() {
    ARCH="$1"
    ARCH_DIR="$WORK/$ARCH"
    PREFIX="$ARCH_DIR/prefix"
    ARCH_FLAGS="-arch $ARCH -mmacosx-version-min=$DEPLOYMENT_TARGET"
    # Keeps build-machine paths out of __FILE__ strings in the libraries.
    PATH_MAP_FLAG="-ffile-prefix-map=$ARCH_DIR/="
    case "$ARCH" in
        arm64) HOST_TRIPLE=aarch64-apple-darwin MESON_CPU_FAMILY=aarch64 FFMPEG_ARCH=aarch64 ;;
        x86_64) HOST_TRIPLE=x86_64-apple-darwin MESON_CPU_FAMILY=x86_64 FFMPEG_ARCH=x86_64 ;;
    esac
    # Only FFmpeg's configure and the libraries' pkg-config files from PREFIX are visible.
    export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
}

build_dav1d() {
    local src="$ARCH_DIR/src/dav1d" build="$ARCH_DIR/src/dav1d/build" cross="$ARCH_DIR/meson-cross.ini"
    unpack "$DAV1D_ARCHIVE" "$DAV1D_SHA256" "$src"
    {
        echo "[binaries]"
        echo "c = ['clang', '-arch', '$ARCH']"
        echo "ar = 'ar'"
        echo "strip = 'strip'"
        echo "pkg-config = '$PKG_CONFIG_TOOL'"
        [[ "$ARCH" == x86_64 ]] && echo "nasm = 'nasm'"
        echo
        echo "[built-in options]"
        echo "c_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET', '$PATH_MAP_FLAG']"
        echo "c_link_args = ['-mmacosx-version-min=$DEPLOYMENT_TARGET']"
        echo
        echo "[host_machine]"
        echo "system = 'darwin'"
        echo "subsystem = 'macos'"
        echo "kernel = 'xnu'"
        echo "cpu_family = '$MESON_CPU_FAMILY'"
        echo "cpu = '$ARCH'"
        echo "endian = 'little'"
    } >"$cross"
    meson setup "$build" "$src" --cross-file "$cross" \
        --prefix "$PREFIX" --libdir lib --buildtype release --default-library static \
        -Denable_tools=false -Denable_tests=false -Denable_examples=false -Denable_docs=false
    meson compile -C "$build" -j "$JOBS"
    meson install -C "$build"
}

build_opus() {
    local src="$ARCH_DIR/src/opus"
    unpack "$OPUS_ARCHIVE" "$OPUS_SHA256" "$src"
    cd "$src"
    ./configure --host="$HOST_TRIPLE" --prefix="$PREFIX" \
        --disable-shared --enable-static --disable-doc --disable-extra-programs \
        --disable-dependency-tracking \
        CC=clang CFLAGS="$ARCH_FLAGS -O2 $PATH_MAP_FLAG" LDFLAGS="$ARCH_FLAGS"
    make -j "$JOBS"
    make install
}

build_libvpx() {
    local src="$ARCH_DIR/src/libvpx" build="$ARCH_DIR/src/libvpx/macbuild"
    local extra=()
    unpack "$LIBVPX_ARCHIVE" "$LIBVPX_SHA256" "$src"
    [[ "$ARCH" == x86_64 ]] && extra+=(--as=nasm)
    mkdir -p "$build"
    cd "$build"
    # libvpx stores its configure arguments in the library (vpx_codec_build_config),
    # so they hold no build-machine paths: configure is called by a relative path
    # and installs to /prefix, which DESTDIR moves to $PREFIX.
    # darwin24 is macOS 15, the deployment target.
    CC=clang CXX=clang++ LD=clang AR=ar ../configure \
        --target="$ARCH-darwin24-gcc" --prefix=/prefix \
        --disable-shared --enable-static --enable-pic \
        --disable-examples --disable-tools --disable-docs --disable-unit-tests \
        --disable-install-docs --disable-install-bins \
        --disable-webm-io --disable-libyuv \
        --enable-vp8 --enable-vp9 --enable-vp9-highbitdepth \
        --enable-runtime-cpu-detect --enable-multithread \
        --extra-cflags="-mmacosx-version-min=$DEPLOYMENT_TARGET" \
        ${extra[@]+"${extra[@]}"}
    make -j "$JOBS"
    make install DESTDIR="$ARCH_DIR"
    [[ "$PREFIX" == "$ARCH_DIR/prefix" ]]
    sed -i '' "s|^prefix=.*|prefix=$PREFIX|" "$PREFIX/lib/pkgconfig/vpx.pc"
}

build_lame() {
    local src="$ARCH_DIR/src/lame"
    unpack "$LAME_ARCHIVE" "$LAME_SHA256" "$src"
    cd "$src"
    ./configure --host="$HOST_TRIPLE" --prefix="$PREFIX" \
        --disable-shared --enable-static \
        --disable-frontend --disable-decoder --disable-analyzer-hooks --disable-gtktest \
        --disable-dependency-tracking \
        CC=clang CFLAGS="$ARCH_FLAGS -O2 $PATH_MAP_FLAG" LDFLAGS="$ARCH_FLAGS"
    make -j "$JOBS"
    make install
}

# The FFmpeg configure arguments for ARCH. Paths are relative to the FFmpeg
# source folder, because ffmpeg -version prints this line.
ffmpeg_configure_args() {
    FFMPEG_ARGS=(
        --arch="$FFMPEG_ARCH"
        --target-os=darwin
    )
    # Building for the other architecture is cross-compiling (nothing built is run).
    [[ "$ARCH" != "$(uname -m)" ]] && FFMPEG_ARGS+=(--enable-cross-compile)
    FFMPEG_ARGS+=(
        --cc=clang
        --cxx=clang++
        --objcc=clang
        --pkg-config="$PKG_CONFIG_TOOL"
        --pkg-config-flags=--static
        --extra-cflags="$ARCH_FLAGS -I../../prefix/include"
        --extra-ldflags="$ARCH_FLAGS -L../../prefix/lib"
        # With --disable-autodetect, configure looks for iconv only in libc, but
        # macOS has it in /usr/lib/libiconv.2.dylib.
        --extra-libs=-liconv
    )
    [[ "$ARCH" == x86_64 ]] && FFMPEG_ARGS+=(--x86asmexe=nasm)
    FFMPEG_ARGS+=(
        --disable-shared
        --enable-static
        --disable-ffplay
        --disable-doc
        --disable-debug
        # Nothing is detected automatically, so only what is listed here is used,
        # whatever else Homebrew or the CI image has installed.
        --disable-autodetect
        --enable-pthreads
        --enable-zlib
        --enable-bzlib
        --enable-iconv
        --enable-videotoolbox
        --enable-audiotoolbox
        --enable-securetransport
        --enable-libdav1d
        --enable-libmp3lame
        --enable-libopus
        --enable-libvpx
    )
}

build_ffmpeg() {
    local src="$ARCH_DIR/src/ffmpeg" arg
    unpack "$FFMPEG_ARCHIVE" "$FFMPEG_SHA256" "$src"
    ffmpeg_configure_args
    for arg in "${FFMPEG_ARGS[@]}"; do
        case "$arg" in
            --enable-gpl | --enable-version3 | --enable-nonfree) die "refusing to configure FFmpeg with $arg" ;;
        esac
    done
    {
        printf './configure'
        for arg in "${FFMPEG_ARGS[@]}"; do
            case "$arg" in
                *" "*) printf " %s='%s'" "${arg%%=*}" "${arg#*=}" ;;
                *) printf ' %s' "$arg" ;;
            esac
        done
        printf '\n'
    } >"$ARCH_DIR/ffmpeg-configure.txt"
    cd "$src"
    ./configure "${FFMPEG_ARGS[@]}" || {
        tail -n 60 ffbuild/config.log
        exit 1
    }
    make -j "$JOBS" ffmpeg ffprobe
    # ffmpeg and ffprobe are stripped copies of ffmpeg_g and ffprobe_g.
    [[ -x ffmpeg && -x ffprobe ]]
}

# A component is rebuilt when its stamp is missing. All stamps (and the whole
# architecture folder) are dropped whenever this script changes.
build_arch() {
    set_arch_env "$1"
    local script_hash component
    script_hash="$(sha256_of "$SCRIPT_PATH")"
    if [[ -f "$ARCH_DIR/.script-sha256" && "$(cat "$ARCH_DIR/.script-sha256")" != "$script_hash" ]]; then
        log "[$ARCH] The script changed; rebuilding from scratch"
        rm -rf "$ARCH_DIR"
    fi
    mkdir -p "$ARCH_DIR/src" "$ARCH_DIR/logs" "$ARCH_DIR/stamps" "$PREFIX"
    echo "$script_hash" >"$ARCH_DIR/.script-sha256"

    for component in dav1d opus libvpx lame ffmpeg; do
        if [[ -f "$ARCH_DIR/stamps/$component" ]]; then
            log "[$ARCH] $component is already built"
            continue
        fi
        log "[$ARCH] Building $component"
        run_logged "$ARCH_DIR/logs/$component.log" "build_$component"
        touch "$ARCH_DIR/stamps/$component"
    done

    # Static libraries only: a stray dylib would be linked instead and break the bundle.
    if compgen -G "$PREFIX/lib/*.dylib" >/dev/null; then
        die "[$ARCH] shared libraries found in $PREFIX/lib"
    fi
}

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

# assemble STAGE – puts ffmpeg and ffprobe (joined with lipo for universal) in STAGE.
assemble() {
    local stage="$1" program arch inputs
    rm -rf "$stage"
    mkdir -p "$stage"
    for program in ffmpeg ffprobe; do
        inputs=()
        for arch in $ARCHS; do
            inputs+=("$WORK/$arch/src/ffmpeg/$program")
        done
        if ((${#inputs[@]} == 1)); then
            cp "${inputs[0]}" "$stage/$program"
        else
            lipo -create -output "$stage/$program" "${inputs[@]}"
        fi
        chmod 755 "$stage/$program"
        # The linker signs only arm64 output; sign every slice ad hoc so the
        # binaries are consistent. Release signing replaces this signature.
        codesign --force --sign - "$stage/$program"
    done
}

write_licenses() {
    local dest="$1" first_arch src arch
    first_arch="${ARCHS%% *}"
    src="$WORK/$first_arch/src"
    rm -rf "$dest"
    mkdir -p "$dest"
    cp "$src/ffmpeg/COPYING.LGPLv2.1" "$dest/FFmpeg-COPYING.LGPLv2.1"
    cp "$src/ffmpeg/LICENSE.md" "$dest/FFmpeg-LICENSE.md"
    cp "$src/lame/COPYING" "$dest/LAME-COPYING"
    cp "$src/opus/COPYING" "$dest/opus-COPYING"
    cp "$src/libvpx/LICENSE" "$dest/libvpx-LICENSE"
    cp "$src/libvpx/PATENTS" "$dest/libvpx-PATENTS"
    cp "$src/dav1d/COPYING" "$dest/dav1d-COPYING"

    {
        cat <<EOF
FFmpeg in Nab
===================

The ffmpeg and ffprobe executables bundled with Nab are FFmpeg $FFMPEG_VERSION,
built by scripts/build-ffmpeg.sh in the Nab repository from the unmodified
source releases listed below, as static executables for macOS $DEPLOYMENT_TARGET and later
($ARCHS). Compiler: $(clang --version | head -n 1); macOS SDK $(xcrun --sdk macosx --show-sdk-version).

License: GNU Lesser General Public License version 2.1 or later (LGPL v2.1+).
The build does not enable FFmpeg's GPL, version 3 or nonfree parts.
Apple's VideoToolbox, AudioToolbox, Security (Secure Transport) and other system
libraries are linked dynamically from macOS and are not included.

Components
----------

FFmpeg $FFMPEG_VERSION
  License: LGPL-2.1-or-later (FFmpeg-COPYING.LGPLv2.1, FFmpeg-LICENSE.md)
  Source:  $FFMPEG_URLS
  SHA-256: $FFMPEG_SHA256

dav1d $DAV1D_VERSION (AV1 decoder)
  License: BSD-2-Clause (dav1d-COPYING)
  Source:  $DAV1D_URLS
  SHA-256: $DAV1D_SHA256

libopus $OPUS_VERSION (Opus codec)
  License: BSD-3-Clause (opus-COPYING)
  Source:  ${OPUS_URLS%% *}
  SHA-256: $OPUS_SHA256

libvpx $LIBVPX_VERSION (VP8/VP9 codec)
  License: BSD-3-Clause and an additional patent grant (libvpx-LICENSE, libvpx-PATENTS)
  Source:  $LIBVPX_URLS
  SHA-256: $LIBVPX_SHA256

LAME $LAME_VERSION (libmp3lame MP3 encoder)
  License: LGPL-2.0-or-later (LAME-COPYING)
  Source:  $LAME_URLS
  SHA-256: $LAME_SHA256

FFmpeg configure line
---------------------
EOF
        for arch in $ARCHS; do
            echo
            echo "$arch:"
            cat "$WORK/$arch/ffmpeg-configure.txt"
        done
        cat <<EOF

Corresponding source
--------------------

The complete corresponding source code for these executables is the unmodified
release archives at the URLs above; check a download against its SHA-256. The
build script scripts/build-ffmpeg.sh in the Nab source repository builds
these executables from those archives with the configuration shown here.
EOF
    } >"$dest/SOURCES.txt"
}

# thin BINARY ARCH OUT – writes ARCH's slice of BINARY to OUT (a copy if BINARY is thin).
thin() {
    if lipo -info "$1" | grep -q '^Non-fat'; then
        cp "$1" "$3"
    else
        lipo "$1" -thin "$2" -output "$3"
    fi
}

# has_all KIND LIST – checks that `ffmpeg -KIND` lists every name in LIST.
has_all() {
    local kind="$1" list="$2" ffmpeg_bin="$3" available name missing=""
    case "$kind" in
        encoders | decoders) available="$("$ffmpeg_bin" -hide_banner "-$kind" | awk 'NF >= 2 && $1 ~ /^[VASFXBD.]{6}$/ {print $2}')" ;;
        muxers | demuxers) available="$("$ffmpeg_bin" -hide_banner "-$kind" | awk 'NF >= 2 && $1 ~ /^[DE]+$/ {print $2}' | tr ',' '\n')" ;;
        protocols) available="$("$ffmpeg_bin" -hide_banner -protocols | awk 'NF == 1 {print $1}')" ;;
    esac
    for name in $list; do
        grep -qxF -- "$name" <<<"$available" || missing="$missing $name"
    done
    [[ -z "$missing" ]] || die "ffmpeg is missing $kind:$missing"
}

# Encodes a few short files with the built tools, as yt-dlp's post-processors would.
smoke_test() {
    local bin="$1" dir="$2" codecs
    rm -rf "$dir"
    mkdir -p "$dir"
    local ffmpeg=("$bin/ffmpeg" -hide_banner -loglevel error -y)
    local source=(-f lavfi -i "testsrc2=duration=1:size=320x240:rate=25" -f lavfi -i "sine=frequency=440:duration=1")

    "${ffmpeg[@]}" "${source[@]}" -c:v libvpx-vp9 -b:v 300k -c:a libopus -shortest "$dir/test.webm"
    "${ffmpeg[@]}" -f lavfi -i "sine=frequency=440:duration=1" -c:a libmp3lame -q:a 4 "$dir/test.mp3"
    "${ffmpeg[@]}" -f lavfi -i "sine=frequency=440:duration=1" -c:a aac "$dir/test.m4a"
    "${ffmpeg[@]}" -f lavfi -i "testsrc2=size=320x240" -frames:v 1 "$dir/test.png"
    "${ffmpeg[@]}" -i "$dir/test.png" "$dir/test.jpg"
    "${ffmpeg[@]}" -i "$dir/test.webm" -c copy "$dir/test.mkv"

    codecs="$("$bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$dir/test.webm" | tr '\n' ' ')"
    [[ "$codecs" == "vp9 opus " ]] || die "smoke test: test.webm has '$codecs', expected vp9 and opus"
    codecs="$("$bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$dir/test.mp3")"
    [[ "$codecs" == mp3 ]] || die "smoke test: test.mp3 has '$codecs'"
    codecs="$("$bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$dir/test.m4a")"
    [[ "$codecs" == aac ]] || die "smoke test: test.m4a has '$codecs'"
    codecs="$("$bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$dir/test.jpg")"
    [[ "$codecs" == mjpeg ]] || die "smoke test: test.jpg has '$codecs'"

    # VideoToolbox needs the Mac's media engine, which some virtual machines lack.
    if "${ffmpeg[@]}" "${source[@]}" -c:v h264_videotoolbox -b:v 1M -c:a aac -shortest "$dir/test.mp4" 2>"$dir/videotoolbox.log"; then
        codecs="$("$bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$dir/test.mp4" | tr '\n' ' ')"
        [[ "$codecs" == "h264 aac " ]] || die "smoke test: test.mp4 has '$codecs', expected h264 and aac"
    else
        warn "h264_videotoolbox could not encode on this machine (no hardware encoder?): $(head -n 3 "$dir/videotoolbox.log")"
    fi
}

# verify BIN_DIR LICENSE_DIR – fails unless the output is complete, LGPL, and
# links only system libraries.
verify() {
    local bin="$1" licenses="$2" program arch archs expected deps bad minos slice version_info license_text
    local tmp="$WORK/verify"
    rm -rf "$tmp"
    mkdir -p "$tmp"

    [[ "$(ls -A "$bin" 2>/dev/null | tr '\n' ' ')" == "ffmpeg ffprobe " ]] ||
        die "$bin must contain exactly ffmpeg and ffprobe (found: $(ls -A "$bin" 2>/dev/null | tr '\n' ' '))"
    for name in SOURCES.txt FFmpeg-COPYING.LGPLv2.1 FFmpeg-LICENSE.md LAME-COPYING opus-COPYING libvpx-LICENSE libvpx-PATENTS dav1d-COPYING; do
        [[ -s "$licenses/$name" ]] || die "missing license file: $licenses/$name"
    done

    expected="$(tr ' ' '\n' <<<"$ARCHS" | sort | xargs)"
    for program in ffmpeg ffprobe; do
        [[ -x "$bin/$program" ]] || die "$bin/$program is not executable"
        archs="$(lipo -archs "$bin/$program" | tr ' ' '\n' | sort | xargs)"
        [[ "$archs" == "$expected" ]] || die "$program has architectures '$archs', expected '$expected'"
        codesign --verify --strict "$bin/$program" || die "$program has no valid code signature"
        for arch in $archs; do
            deps="$(otool -arch "$arch" -L "$bin/$program" | tail -n +2 | awk '{print $1}')"
            bad="$(grep -vE '^(/usr/lib/|/System/Library/)' <<<"$deps" || true)"
            [[ -z "$bad" ]] || die "$program ($arch) links non-system libraries: $bad"
            minos="$(otool -arch "$arch" -l "$bin/$program" | awk '$1 == "cmd" && $2 == "LC_BUILD_VERSION" {f = 1} f && $1 == "minos" {print $2; exit}')"
            [[ "$minos" == "$DEPLOYMENT_TARGET" ]] || die "$program ($arch) has minimum macOS '$minos', expected $DEPLOYMENT_TARGET"
            slice="$tmp/$program-$arch"
            thin "$bin/$program" "$arch" "$slice"
            grep -aq 'LGPL version 2.1 or later' "$slice" || die "$program ($arch) does not carry FFmpeg's LGPL license string"
            if grep -aqE -- '--enable-(gpl|version3|nonfree)' "$slice"; then
                die "$program ($arch) was configured with GPL, version3 or nonfree parts"
            fi
            if grep -aqF -- "$ROOT" "$slice"; then
                die "$program ($arch) contains the build folder path $ROOT"
            fi
        done
    done

    if ! "$bin/ffmpeg" -hide_banner -version >/dev/null 2>&1; then
        warn "cannot run $bin/ffmpeg on this Mac; skipped the license, codec and smoke tests"
        return
    fi
    # -L wraps its text; join it into one line before matching phrases.
    license_text="$("$bin/ffmpeg" -hide_banner -L | tr -s ' \n' '  ')"
    grep -q 'GNU Lesser General Public License' <<<"$license_text" &&
        grep -q 'version 2.1 of the License' <<<"$license_text" &&
        ! grep -q 'GNU General Public License' <<<"$license_text" ||
        die "ffmpeg -L does not report the LGPL v2.1+: $license_text"
    version_info="$("$bin/ffmpeg" -hide_banner -version)"
    if grep -qE -- '--enable-(gpl|version3|nonfree)' <<<"$version_info"; then
        die "ffmpeg -version shows a GPL, version3 or nonfree configuration"
    fi
    "$bin/ffprobe" -hide_banner -version >/dev/null

    has_all encoders "$REQUIRED_ENCODERS" "$bin/ffmpeg"
    has_all decoders "$REQUIRED_DECODERS" "$bin/ffmpeg"
    has_all muxers "$REQUIRED_MUXERS" "$bin/ffmpeg"
    has_all demuxers "$REQUIRED_DEMUXERS" "$bin/ffmpeg"
    has_all protocols "$REQUIRED_PROTOCOLS" "$bin/ffmpeg"
    smoke_test "$bin" "$tmp/smoke"
    rm -rf "$tmp"
    log "Checked $bin: $expected, LGPL v2.1+, system libraries only, required codecs present"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
    if ((CHECK_ONLY)); then
        verify "$OUT_BIN" "$OUT_LICENSES"
        return
    fi

    if ((CLEAN)) && [[ -d "$WORK" ]]; then
        log "Deleting $WORK (keeping host-tools/)"
        find "$WORK" -mindepth 1 -maxdepth 1 ! -name host-tools -exec rm -rf {} +
    fi

    check_build_tools
    log "Building FFmpeg $FFMPEG_VERSION for $ARCHS (macOS $DEPLOYMENT_TARGET+, $JOBS jobs)"
    fetch_all

    local arch
    for arch in $ARCHS; do
        build_arch "$arch"
    done

    local stage="$WORK/stage"
    assemble "$stage/ffmpeg"
    write_licenses "$stage/licenses"
    verify "$stage/ffmpeg" "$stage/licenses"

    rm -rf "$OUT_BIN" "$OUT_LICENSES"
    mkdir -p "$(dirname "$OUT_BIN")" "$(dirname "$OUT_LICENSES")"
    mv "$stage/ffmpeg" "$OUT_BIN"
    mv "$stage/licenses" "$OUT_LICENSES"
    rm -rf "$stage"

    log "Done:"
    ls -l "$OUT_BIN" >&2
    log "Licenses and sources: $OUT_LICENSES"
}

main
