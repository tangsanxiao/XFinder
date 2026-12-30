#!/usr/bin/env bash
# Build only the standalone CLI tools needed by yt-dlp, without third-party codecs.
set -euo pipefail
SOURCE="${1:?FFmpeg tar.xz required}"
OUT="${2:?Output directory required}"
mkdir -p "$OUT"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/xfinder-ffmpeg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
tar -xf "$SOURCE" -C "$WORK" --strip-components 1
cp "$WORK/COPYING.LGPLv2.1" "$OUT/FFmpeg-LGPL-2.1.txt"
(
    cd "$WORK"
    export MACOSX_DEPLOYMENT_TARGET=13.0
    ./configure --cc=clang --disable-autodetect --disable-doc --disable-debug \
        --disable-ffplay --disable-avdevice --disable-gpl --disable-nonfree \
        --enable-zlib --enable-securetransport --disable-encoders --enable-encoder=aac \
        --disable-decoders --enable-decoder=aac,opus,vorbis,mp3,flac,alac,h264,hevc,vp8,vp9,av1,mpeg4,mpeg2video \
        --disable-filters --enable-filter=aresample,scale,format,trim,atrim,null,anull
    make -j "${XFINDER_MEDIA_JOBS:-6}" ffmpeg ffprobe
)
install -m 755 "$WORK/ffmpeg" "$WORK/ffprobe" "$OUT/"
