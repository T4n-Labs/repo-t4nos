# Konstanta & helper bersama. TIDAK ada side effect selain assignment.
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VP="$REPO_DIR/void-packages"
TPL="$REPO_DIR/pkg-template"
GH_REPO="T4n-Labs/repo-t4nos"
ALL=(x86_64 x86_64-musl aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl i686)

FIX_MUTABLE=(common/shlibs)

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

# Triplet cross-compiler untuk target.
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

# === Helper: kalibrasi cmpver ===
_cmpver_calibrate(){
    command -v xbps-uhelper >/dev/null 2>&1 || return 1
    set +e
    local gt_out gt_rc lt_out lt_rc
    gt_out=$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null); gt_rc=$?
    lt_out=$(xbps-uhelper cmpver 1.0_1 2.0_1 2>/dev/null); lt_rc=$?
    set -e
    [ "$gt_out/$gt_rc" = "$lt_out/$lt_rc" ] && return 1
    printf '%s/%s\n' "$gt_out" "$gt_rc"
}

_GT=""
_gt(){
    [ -n "$_GT" ] || _GT=$(_cmpver_calibrate) || return 1
    local o r
    set +e; o=$(xbps-uhelper cmpver "$1" "$2" 2>/dev/null); r=$?; set -e
    [ "$o/$r" = "$_GT" ]
}

# === Helper: ekstrak ver_rev & arch dari nama file xbps (anti-regex pkg ber-'+') ===
_parse_xbps_fn(){
    local pkg="$1" fn="$2"
    if [[ "$fn" != "${pkg}-"* ]] || [[ "$fn" != *.xbps ]]; then return 1; fi
    local base="${fn%.xbps}"
    _ARCH="${base##*.}"
    local pkgver="${base%.*}"
    _VER_REV="${pkgver#${pkg}-}"
    [[ "$_VER_REV" =~ _[0-9]+$ ]]
}

# === Helper: semua versi di release (ver_rev arch) ===
_release_versions(){
    local pkg="$1" tag fn
    local -a tags=(); mapfile -t tags < <(tpl_supported "$pkg")
    for tag in "${tags[@]}"; do
        gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1 || continue
        while IFS= read -r fn; do
            if _parse_xbps_fn "$pkg" "$fn"; then
                printf '%s %s\n' "$_VER_REV" "$_ARCH"
            fi
        done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
    done
}

# === Helper: current PUBLISH = versi tertinggi di release (pakai _gt) ===
_published_current(){
    local pkg="$1" v max=""
    while IFS=' ' read -r v _; do
        [ -z "$v" ] && continue
        if [ -z "$max" ]; then max="$v"; continue; fi
        if _gt "$v" "$max"; then max="$v"; fi
    done < <(_release_versions "$pkg")
    echo "$max"
}

# === Helper: versi dari binpkgs lokal ===
_local_versions(){
    local pkg="$1" f b vr
    shopt -s nullglob
    for f in "$VP"/hostdir/binpkgs/${pkg}-*.xbps; do
        b=$(basename "$f"); b="${b%.xbps}"; vr="${b%.*}"; vr="${vr#${pkg}-}"
        printf '%s\n' "$vr"
    done
    shopt -u nullglob
}

# === Grid pager 4 kolom (column-major), 12 per halaman ===
_PAGE=12; _COLS=4
_GRID=()
_grid_show(){
    local title="$1" page="$2" n=${#_GRID[@]}
    local pages=$(( (n + _PAGE - 1) / _PAGE )); [ "$pages" -lt 1 ] && pages=1
    echo "" >&2
    
    # Tampilkan info halaman HANYA jika lebih dari 1 halaman
    if [ "$pages" -gt 1 ]; then
        info "$title — halaman $page/$pages" >&2
    else
        info "$title" >&2
    fi

    local start=$(( (page-1)*_PAGE ))
    local end=$(( start+_PAGE ))
    [ "$end" -gt "$n" ] && end=$n
    local rows=$(( (_PAGE+_COLS-1)/_COLS )) r c idx line
    for ((r=0; r<rows; r++)); do
        line=""
        for ((c=0; c<_COLS; c++)); do
            idx=$(( start + c*rows + r ))
            if [ "$idx" -lt "$end" ]; then
                # Lebar 18 karakter per kolom agar rapi
                line+="$(printf '[%d] %-15s' $((idx+1)) "${_GRID[$idx]}")"
            fi
        done
        printf '%s\n' "$line" >&2
    done
}

# === Helper: read prompt yang aman dari SIGINT I/O Error ===
_read_prompt(){
    local prompt="$1" ans_var="$2" rc=0
    printf "%s" "$prompt" >&2
    read -r "$ans_var" 2>/dev/null || rc=$?
    if [ "$rc" -ge 128 ]; then
        return 130
    elif [ "$rc" -ne 0 ]; then
        return 1
    fi
    return 0
}

# === Helper: tanya user apakah mau memantau CI secara langsung ===
_watch_ci_prompt(){
    local ans="" rc
    _read_prompt "[?] Lihat proses CI sekarang? [Y/n] " ans
    rc=$?
    if [ "$rc" -eq 130 ]; then exit 130; fi
    
    # Jika user mengetik 'n' atau 'no', abaikan
    if [[ ${ans,,} == n* ]]; then
        info "Abaikan pantau. Cek manual: gh run list -R $GH_REPO -w process.yml"
        return 0
    fi

    # Default (Enter/y): cari run ID terbaru dan pantau
    local rid
    rid=$(gh run list -R "$GH_REPO" -w process.yml -L 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null)
    if [ -n "$rid" ]; then
        info "Memantau run $rid..."
        gh run watch "$rid" -R "$GH_REPO" || warn "gh run watch gagal/dibatalkan"
    else
        warn "tidak bisa menemukan run ID untuk dipantau. Cek manual: gh run list -R $GH_REPO -w process.yml"
    fi
}