#!/bin/bash
# Build host: Apple Silicon, Xcode, CMake, pkg-config, Bison 3+ and Flex.
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && pwd)
work=${PGTOOLS_WORK:-"$HOME/Library/Caches/SequelPG/pg-tools"}
mkdir -p "$work"/{downloads,src}
cd "$work"
work=$PWD
prefix="$work/deps"
export MACOSX_DEPLOYMENT_TARGET=14.4
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export CC="$(xcrun -f clang)" CXX="$(xcrun -f clang++)"
export CFLAGS="-O2 -arch arm64 -mmacosx-version-min=14.4 -Wl,-headerpad_max_install_names"
export CPPFLAGS="-I$prefix/include" LDFLAGS="-arch arm64 -L$prefix/lib -Wl,-headerpad_max_install_names"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
unset PKG_CONFIG_PATH CPATH LIBRARY_PATH
jobs=${PGTOOLS_JOBS:-$(sysctl -n hw.ncpu)}
[[ $(uname -m) == arm64 ]]
fetch() {
    local file="$work/downloads/$1"
    if [[ ! -f "$file" ]]; then
        curl -fLSs --retry 3 "$2" -o "$file.part"
        mv "$file.part" "$file"
    fi
    echo "$3  $file" | shasum -a 256 -c -
}
unpack() {
    if [[ ! -d "$work/src/$2" ]]; then
        mkdir -p "$work/src/$2.tmp"
        tar xf "$work/downloads/$1" -C "$work/src/$2.tmp" --strip-components=1
        mv "$work/src/$2.tmp" "$work/src/$2"
    fi
    cd "$work/src/$2"
}
fetch ssl.tar.gz https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz 809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
fetch zstd.tar.gz https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3
fetch lz4.tar.gz https://github.com/lz4/lz4/archive/refs/tags/v1.10.0.tar.gz 537512904744b35e232912055ccf8ec66d768639ff3abe5788d90d792ec5f48b
fetch cacert.pem https://curl.se/ca/cacert-2026-12-03.pem e356a5219f234da64b8589947e3a6f1ed9fc0906358c8d354d804bf3c0ff2f12
fetch MPL.txt https://www.mozilla.org/media/MPL/2.0/index.815ca599c9df.txt fab3dd6bdab226f1c08630b1dd917e11fcb4ec5e1e020e2c16f83a0a13863e85
unpack ssl.tar.gz openssl-3.5.10
if [[ ! -f "$prefix/lib/libssl.3.dylib" ]]; then
    ./Configure darwin64-arm64-cc shared no-tests no-module no-engine no-autoload-config --prefix="$prefix" --libdir=lib
    make -j"$jobs" build_libs
    make install_dev
fi
for lib in lz4 zstd; do
    if [[ $lib == lz4 ]]; then
        unpack lz4.tar.gz lz4-1.10.0
        flags=(-DBUILD_STATIC_LIBS=ON -DLZ4_BUILD_CLI=OFF -DLZ4_BUILD_LEGACY_LZ4C=OFF)
    else
        unpack zstd.tar.gz zstd-1.5.7
        flags=(-DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_TESTS=OFF -DZSTD_BUILD_CONTRIB=OFF -DZSTD_BUILD_STATIC=ON)
    fi
    cmake -S build/cmake -B "$work/build-$lib" -DCMAKE_INSTALL_NAME_DIR="$prefix/lib" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=ON -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.4 "${flags[@]}"
    cmake --build "$work/build-$lib" --parallel "$jobs"
    cmake --install "$work/build-$lib"
done

for entry in \
    15.20:30e65cbbb771a39b553ed2df7e65622e65647aed55dbc19bd0fe853ff0a08442 \
    16.16:9d5cd8633043b75740d5d59749c6b7365e6aeb53c47098b1a5e80bb18f87881a \
    17.12:9cf136a703d8ee2f83465c43be4e9e8e7930c82b0bfba13be7e2537be769ac55 \
    18.7:441dfae4280cae3e0425e5f876f80559fb0731c140f1aae22b3e5a54d0411bfd \
    19.0:a89fd70efbad6a08c7dbed8d4872e3af30170d9e5ca9dc7906523be95b4e692d; do
    version=${entry%:*}
    fetch "pg-$version.tar.bz2" "https://ftp.postgresql.org/pub/source/v$version/postgresql-$version.tar.bz2" "${entry#*:}"
    unpack "pg-$version.tar.bz2" "postgresql-$version"
    dest="$work/pg-$version"
    if [[ ! -f config.status ]]; then
        ./configure --prefix="$dest" --without-icu --without-readline --with-ssl=openssl --with-lz4 --with-zstd --without-ldap --without-gssapi --disable-nls
    fi
    make -j"$jobs" -C src/backend generated-headers
    make -j"$jobs" -C src/interfaces/libpq all
    mkdir -p "$dest/static"
    for tool in pg_dump psql; do
        # libpq and its static dependencies are private to this executable.
        # A linker map lets packaging verify which archives actually contributed.
        rm -f "src/bin/$tool/$tool"
        make -j"$jobs" -C "src/bin/$tool" "$tool" \
            "libpq=$PWD/src/interfaces/libpq/libpq.a" \
            "LIBS=$PWD/src/common/libpgcommon.a $PWD/src/common/libpgcommon_shlib.a $PWD/src/port/libpgport.a $prefix/lib/libzstd.a $prefix/lib/liblz4.a $prefix/lib/libssl.a $prefix/lib/libcrypto.a -lz -lm" \
            "LDFLAGS_EX=-Wl,-dead_strip,-map,$dest/static/$tool.map"
        cp "src/bin/$tool/$tool" "$dest/static/$tool"
    done
done
python3 "$scripts/package-pg-tools.py" "$work"
