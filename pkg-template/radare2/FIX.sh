#!/bin/sh
# FIX.sh — radare2: SONAME + cross-compile exe_wrapper dengan sysroot (-L).
set -eu

: "${T4N_PKG:=radare2}"
: "${T4N_VERSION:=$(sed -n 's/^version=//p' template)}"
: "${T4N_REVISION:=$(sed -n 's/^revision=//p' template)}"
: "${T4N_TARGET_ARCH:=$(xbps-uhelper arch)}"
: "${T4N_HOST_ARCH:=$(xbps-uhelper arch)}"

# 1. Cross-compile fix
_is_cross=0
if [ "$T4N_TARGET_ARCH" != "$T4N_HOST_ARCH" ]; then
    case "$T4N_TARGET_ARCH" in
        i686) ;;   # native-32 pada x86_64, tidak butuh QEMU/cross-wrapper
        *)    _is_cross=1 ;;
    esac
fi

if [ "$_is_cross" = 1 ]; then
    echo "FIX: Cross-compile terdeteksi ($T4N_TARGET_ARCH != $T4N_HOST_ARCH)" >&2

    # 1a. Gunakan bundled magic & lz4 saat cross-compile
    if ! grep -q "use_sys_magic=false" template; then
        sed -i 's/-Duse_sys_magic=true/-Duse_sys_magic=false/g' template
        sed -i 's/-Duse_sys_lz4=true/-Duse_sys_lz4=false/g' template
        if ! grep -q "use_sys_magic=false" template; then
            sed -i 's/configure_args="/configure_args="-Duse_sys_magic=false -Duse_sys_lz4=false /' template
        fi
    fi

    # 1b. Tambahkan QEMU ke hostmakedepends khusus untuk target ARM/AArch64
    case "$T4N_TARGET_ARCH" in
        aarch64*|arm*)
            if ! grep -q "qemu-user-aarch64" template; then
                sed -i 's/hostmakedepends="/hostmakedepends="qemu-user-aarch64 qemu-user-arm /' template
            fi
            ;;
    esac

    # 1c. Override do_configure() agar exe_wrapper + sysroot (-L) disuntikkan ke xbps_meson.cross
    if ! grep -q "T4N_CROSS_CONFIGURE" template; then
        cat >> template <<'EOF'

# T4N_CROSS_CONFIGURE — inject exe_wrapper dengan -L ${XBPS_CROSS_BASE} ke xbps_meson.cross
do_configure() {
    : ${meson_cmd:=meson}
    : ${meson_builddir:=build}
    : ${meson_nativefile:="${XBPS_WRAPPERDIR}/meson/xbps_meson.native"}
    : ${meson_crossfile:="${XBPS_WRAPPERDIR}/meson/xbps_meson.cross"}

    if [ "$CROSS_BUILD" ]; then
        case "$XBPS_TARGET_MACHINE" in
            aarch64*) _t4n_qemu="/usr/bin/qemu-aarch64" ;;
            arm*)     _t4n_qemu="/usr/bin/qemu-arm" ;;
            *)        _t4n_qemu="" ;;
        esac
        if [ -n "$_t4n_qemu" ] && [ -x "$_t4n_qemu" ] && [ -f "$meson_crossfile" ]; then
            sed -i '/^exe_wrapper/d' "$meson_crossfile"
            sed -i "s|\[binaries\]|[binaries]\nexe_wrapper = ['${_t4n_qemu}', '-L', '${XBPS_CROSS_BASE}']|" "$meson_crossfile"
        fi
        configure_args+=" --cross-file=${meson_crossfile}"
    else
        configure_args+=" --native-file=${meson_nativefile}"
    fi

    export AR="gcc-ar"
    ${meson_cmd} setup ${configure_args} . ${meson_builddir}
}
EOF
    fi
fi

# 2. SONAME mapping ke common/shlibs
map="${T4N_VP:-../..}/common/shlibs"
pkg="${T4N_PKG}-${T4N_VERSION}_${T4N_REVISION:-1}"

[ -f "$map" ] || { echo "FIX: tidak ada $map" >&2; exit 1; }

sed -i -E '/^(libr_[a-z0-9_]+|libsdb)\.so\.[0-9.]+[[:blank:]]+radare2-/d' "$map"
for l in core config cons util flag arch asm bin anal lang debug egg bp \
         search io socket syscall fs magic reg main muta esil; do
    printf 'libr_%s.so.%s %s\n' "$l" "$T4N_VERSION" "$pkg"
done >> "$map"
printf 'libsdb.so.2.6.2 %s\n' "$pkg" >> "$map"
