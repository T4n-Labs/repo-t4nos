# Konstanta & helper bersama. TIDAK ada side effect selain assignment.
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VP="$REPO_DIR/void-packages"
TPL="$REPO_DIR/pkg-template"
GH_REPO="T4n-Labs/repo-t4nos"
ALL=(x86_64 x86_64-musl aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl i686)

# FIX_MUTABLE: file upstream yang mungkin dimutasi FIX.sh. Di-revert sebelum git pull.
FIX_MUTABLE=(common/shlibs)

# Host arch deteksi musl-aware (dulu `uname -m` salah di Void musl)
HOST_ARCH="$(xbps-uhelper arch 2>/dev/null || true)"
if [ -z "$HOST_ARCH" ]; then
    if ls /lib/ld-musl-* >/dev/null 2>&1; then HOST_ARCH="$(uname -m)-musl"
    else HOST_ARCH="$(uname -m)"; fi
fi

B='\033[0;34m'; G='\033[0;32m'; Y='\033[1;33m'; R='\033[0;31m'; N='\033[0m'
info(){ printf "${B}[INFO]${N} %s\n" "$*" >&2; }
ok(){   printf "${G}[OK]${N} %s\n"   "$*" >&2; }
warn(){ printf "${Y}[WARN]${N} %s\n" "$*" >&2; }
err(){  printf "${R}[ERROR]${N} %s\n" "$*" >&2; }
die(){  err "$*"; exit 1; }

need(){ command -v "$1" >/dev/null 2>&1 || die "$1 belum terinstal"; }
name_safe(){ printf '%s' "$1" | grep -qE '^[A-Za-z0-9._+-]+$'; }
pkg_safe(){ name_safe "$1" || return 1; case "$1" in .*|-*) return 1 ;; esac; return 0; }
in_list(){ case " $1 " in *" $2 "*) return 0 ;; esac; return 1; }

# Triplet yang dipakai xbps-src untuk target cross-compile.
# Fakta dari log + xbps-query -R (Nov 2026):
#   - aarch64, aarch64-musl: triplet tersedia di repo → OK
#   - armv6l, armv6l-musl:   triplet tersedia di repo (cross-arm-linux-*) → OK
#   - armv7l, armv7l-musl:   xbps-src pakai armv7l-linux-* TAPI package
#                            cross-armv7l-* TIDAK ada di repo default Void.
#                            → cross-compile armv7l TIDAK mungkin dari x86_64
#                            dengan toolchain repo. Perlu build manual atau
#                            build native di hardware ARM.
cross_triplet_for(){
    case "$1" in
        aarch64)      printf 'aarch64-linux-gnu\n' ;;
        aarch64-musl) printf 'aarch64-linux-musl\n' ;;
        armv6l)       printf 'arm-linux-gnueabihf\n' ;;
        armv6l-musl)  printf 'arm-linux-musleabihf\n' ;;
        armv7l)       printf 'armv7l-linux-gnueabihf\n' ;;
        armv7l-musl)  printf 'armv7l-linux-musleabihf\n' ;;
        *) return 1 ;;
    esac
}

# Package cross-compiler yang dibutuhkan untuk target.
cross_pkg_for(){
    local t; t=$(cross_triplet_for "$1") || return 1
    printf 'cross-%s\n' "$t"
}

# QEMU user-mode tersedia? (via binfmt_misc)
qemu_available_for(){
    case "$1" in
        aarch64|aarch64-musl)
            ls /proc/sys/fs/binfmt_misc/qemu-aarch64 >/dev/null 2>&1 ;;
        armv6l|armv6l-musl|armv7l|armv7l-musl)
            ls /proc/sys/fs/binfmt_misc/qemu-arm >/dev/null 2>&1 ;;
        *) return 0 ;;  # native atau native-32; tidak butuh qemu
    esac
}

# Apakah target butuh cross-compile (bukan native/native-32)?
target_needs_cross(){
    local target="$1"
    local hb="${HOST_ARCH%-musl}" hl=glibc
    [[ $HOST_ARCH == *-musl ]] && hl=musl
    local tb="${target%-musl}" tl=glibc
    [[ $target == *-musl ]] && tl=musl

    [ "$target" = "$HOST_ARCH" ] && return 1
    [ "$tb" = i686 ] && [ "$hb" = x86_64 ] && [ "$hl" = "$tl" ] && return 1
    return 0
}

# Masterdir yang dipakai xbps-src untuk target (host masterdir untuk cross)
masterdir_for_target(){
    local target="$1"
    local hb="${HOST_ARCH%-musl}" hl=glibc
    [[ $HOST_ARCH == *-musl ]] && hl=musl
    local tb="${target%-musl}" tl=glibc
    [[ $target == *-musl ]] && tl=musl

    if [ "$target" = "$HOST_ARCH" ]; then printf '%s\n' "$HOST_ARCH"; return 0; fi
    if [ "$tb" = "$hb" ]; then printf '%s\n' "$target"; return 0; fi
    if [ "$tb" = i686 ] && [ "$hb" = x86_64 ] && [ "$hl" = "$tl" ]; then printf '%s\n' "i686"; return 0; fi
    local hm="$hb"; [ "$tl" = musl ] && hm="$hb-musl"
    printf '%s\n' "$hm"
}

# Triplet cross-compiler untuk target (fakta dari xbps-query -R + log build):
#   aarch64/aarch64-musl → cross-aarch64-linux-{gnu,musl}
#   armv6l/armv6l-musl   → cross-arm-linux-{gnueabi,musleabi}hf
#   armv7l/armv7l-musl   → cross-armv7l-linux-* (TIDAK ada di repo default Void)
cross_triplet_for(){
    case "$1" in
        aarch64)      printf 'aarch64-linux-gnu\n' ;;
        aarch64-musl) printf 'aarch64-linux-musl\n' ;;
        armv6l)       printf 'arm-linux-gnueabihf\n' ;;
        armv6l-musl)  printf 'arm-linux-musleabihf\n' ;;
        armv7l)       printf 'armv7l-linux-gnueabihf\n' ;;
        armv7l-musl)  printf 'armv7l-linux-musleabihf\n' ;;
        *) return 1 ;;
    esac
}

cross_pkg_for(){
    local t; t=$(cross_triplet_for "$1") || return 1
    printf 'cross-%s\n' "$t"
}

qemu_available_for(){
    case "$1" in
        aarch64|aarch64-musl)
            ls /proc/sys/fs/binfmt_misc/qemu-aarch64 >/dev/null 2>&1 ;;
        armv6l|armv6l-musl|armv7l|armv7l-musl)
            ls /proc/sys/fs/binfmt_misc/qemu-arm >/dev/null 2>&1 ;;
        *) return 0 ;;
    esac
}

target_needs_cross(){
    local target="$1"
    local hb="${HOST_ARCH%-musl}" hl=glibc
    [[ $HOST_ARCH == *-musl ]] && hl=musl
    local tb="${target%-musl}" tl=glibc
    [[ $target == *-musl ]] && tl=musl

    [ "$target" = "$HOST_ARCH" ] && return 1
    [ "$tb" = i686 ] && [ "$hb" = x86_64 ] && [ "$hl" = "$tl" ] && return 1
    return 0
}