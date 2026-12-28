#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Run only in the temporary tree populated by dependencies.py.
set -eu
base=$PWD
mkdir -p out/bin out/lib out/include/libusb-1.0 out/notices
export CFLAGS="-O2 -g0 -ffile-prefix-map=$base=."
(
    cd pkgconf-2.4.3
    ./configure --disable-shared --enable-static --prefix="$base/tools"
    make -j "$JOBS" install
)
(
    cd libusb-1.0.30
    ./configure --disable-static --enable-shared --prefix=/usr/local
    make -j "$JOBS"
    cp libusb/.libs/libusb-1.0.0.dylib ../out/lib/
    cp libusb/libusb.h ../out/include/libusb-1.0/
    cp COPYING ../out/COPYING
)
(
    cd x264-0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee
    ./configure --prefix="$base/tools" --enable-static --disable-cli --disable-opencl
    make -j "$JOBS" install-lib-static
    cp COPYING ../out/notices/x264.txt
    cp AUTHORS ../out/notices/x264-authors.txt
)
(
    cd jellyfin-ffmpeg-8.1.3-1
    export PATH="$base/tools/bin:$PATH"
    export PKG_CONFIG_LIBDIR="$base/tools/lib/pkgconfig"
    pkgconf --static --cflags --libs x264
    ./configure --pkg-config=pkgconf --pkg-config-flags=--static --extra-cflags=-I../tools/include --extra-ldflags=-L../tools/lib \
        --disable-autodetect --disable-shared --enable-static --enable-pthreads \
        --enable-gpl --enable-libx264 --enable-zlib --disable-network \
        --disable-indevs --disable-outdevs --disable-ffplay --disable-debug --disable-doc || { tail -70 ffbuild/config.log; exit 1; }
    make -j "$JOBS" ffmpeg ffprobe
    cp ffmpeg ffprobe ../out/bin/
    cp COPYING.GPLv2 ../out/notices/FFmpeg-GPLv2.txt
    cp COPYING.LGPLv2.1 ../out/notices/FFmpeg-LGPLv2.1.txt
    cp CREDITS ../out/notices/FFmpeg-credits.txt
    cp LICENSE.md ../out/notices/FFmpeg.md
    for tool in ffmpeg ffprobe; do
        codesign --force --sign - "../out/bin/$tool"
    done
)
