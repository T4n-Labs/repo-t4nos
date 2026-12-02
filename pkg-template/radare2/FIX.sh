#!/bin/sh
# FIX.sh — radare2: daftarkan SONAME ke common/shlibs + handle cross-compile.
set -eu

: "${T4N_PKG:=radare2}"
: "${T4N_VERSION:=$(sed -n 's/^version=//p' template)}"
: "${T4N_REVISION:=$(sed -n 's/^revision=//p' template)}"
: "${T4N_TARGET_ARCH:=$(xbps-uhelper arch)}"
: "${T4N_HOST_ARCH:=$(xbps-uhelper arch)}"

# 1. Handle Cross-Compile Bug (libmagic.a wrong format)
# Jika target != host, matikan sys_magic dan sys_lz4 agar pakai versi bundled.
if [ "$T4N_TARGET_ARCH" != "$T4N_HOST_ARCH" ]; then
    echo "FIX: Cross-compile terdeteksi ($T4N_TARGET_ARCH != $T4N_HOST_ARCH). Mematikan sys_magic & sys_lz4..." >&2
    # Hapus flag true, ganti dengan false
    sed -i 's/-Duse_sys_magic=true/-Duse_sys_magic=false/g' template
    sed -i 's/-Duse_sys_lz4=true/-Duse_sys_lz4=false/g' template
    # Pastikan masuk ke configure_args jika belum ada
    if ! grep -q "use_sys_magic=false" template; then
        sed -i 's/configure_args="/configure_args="-Duse_sys_magic=false -Duse_sys_lz4=false /' template
    fi
fi

# 2. Handle SONAME mapping
map="${T4N_VP:-../..}/common/shlibs"
pkg="${T4N_PKG}-${T4N_VERSION}_${T4N_REVISION:-1}"

[ -f "$map" ] || { echo "FIX: tidak ada $map" >&2; exit 1; }

sed -i -E '/^(libr_[a-z0-9_]+|libsdb)\.so\.[0-9.]+[[:blank:]]+radare2-/d' "$map"
for l in core config cons util flag arch asm bin anal lang debug egg bp \
         search io socket syscall fs magic reg main muta esil; do
	printf 'libr_%s.so.%s %s\n' "$l" "$T4N_VERSION" "$pkg"
done >> "$map"
printf 'libsdb.so.2.6.2 %s\n' "$pkg" >> "$map"