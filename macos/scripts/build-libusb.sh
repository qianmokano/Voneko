#!/bin/sh
# Builds libusb from its release source for the oldest macOS Voneko supports.
# Homebrew's libusb only targets the macOS it was bottled for.
#
#   macos/scripts/build-libusb.sh             → macos/Voneko/.build/libusb/{include,lib}
#
# Environment:
#   VONEKO_LIBUSB_BUILD_HOST   ssh host to compile on (default: this Mac). It needs
#                             the same architecture and Xcode or its command line tools.
#   MACOSX_DEPLOYMENT_TARGET  oldest macOS to support (default 15.0)
#
# build-app.sh runs this; it does nothing when the output is up to date.
set -eu
version=1.0.30
sha256=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf

# --tar PREFIX TARGET ARCH: compile here and write the installed tree to stdout
# as a tar. This is the part that runs on the build host.
if [ "${1:-}" = --tar ]; then
	prefix=$2 target=$3 arch=$4
	[ "$(uname -m)" = "$arch" ] || { echo "build host is $(uname -m), need $arch" >&2; exit 1; }
	work=$(mktemp -d)
	trap 'rm -rf "$work"' EXIT
	{
		# A stale SDKROOT would override the SDK xcrun picks.
		unset SDKROOT
		sdk=$(xcrun --sdk macosx --show-sdk-path)
		cc=$(xcrun --sdk macosx --find clang)
		cd "$work"
		curl -fsSL -o src.tar.bz2 "https://github.com/libusb/libusb/releases/download/v$version/libusb-$version.tar.bz2"
		echo "$sha256  src.tar.bz2" | shasum -a 256 -c -
		mkdir src
		tar -xjf src.tar.bz2 -C src --strip-components 1
		cd src
		export MACOSX_DEPLOYMENT_TARGET="$target"
		flags="-O2 -arch $arch -isysroot $sdk -mmacosx-version-min=$target"
		# configure finds pipe2 in the macOS 27 SDK; older systems lack it.
		ac_cv_func_pipe2=no ./configure --prefix="$prefix" --disable-static --disable-dependency-tracking \
			CC="$cc" CFLAGS="$flags" LDFLAGS="-arch $arch -isysroot $sdk -mmacosx-version-min=$target"
		# Calling an API newer than the target without a check is an error.
		make -j"$(sysctl -n hw.ncpu)" CFLAGS="$flags -Werror=unguarded-availability-new"
		make install DESTDIR="$work/stage"
	} >&2 </dev/null
	tar -cf - -C "$work/stage$prefix" include lib
	exit
fi

here=$(cd "$(dirname "$0")" && pwd)
out=$(cd "$here/../Voneko" && pwd)/.build/libusb
target=${MACOSX_DEPLOYMENT_TARGET:-15.0}
arch=$(uname -m)
host=${VONEKO_LIBUSB_BUILD_HOST:-}
stamp="$version $sha256 $target $arch $out"
[ "$(cat "$out/.stamp" 2>/dev/null || true)" = "$stamp" ] && exit 0

echo "building libusb $version for macOS $target on ${host:-this Mac}" >&2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -n "$host" ]; then
	ssh -o BatchMode=yes "$host" "sh -s -- --tar '$out' '$target' '$arch'" <"$here/build-libusb.sh" >"$tmp/libusb.tar"
else
	sh "$here/build-libusb.sh" --tar "$out" "$target" "$arch" >"$tmp/libusb.tar"
fi
rm -rf "$out"
mkdir -p "$out"
tar -xf "$tmp/libusb.tar" -C "$out"
echo "$stamp" >"$out/.stamp"
