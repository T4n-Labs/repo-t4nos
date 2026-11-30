# Environment build: clone, bootstrap, sync template, flag xbps-src.

cmd_setup(){
    if [ -d "$VP/.git" ]; then
        ok "void-packages sudah ada"
        if [ -f "$VP/.git/shallow" ]; then
            info "Clone shallow terdeteksi — mengambil history penuh (bisa lama)..."
            (cd "$VP" && git fetch --unshallow) || warn "unshallow gagal, lanjut dengan yang ada"
        fi
    else
        info "Clone void-packages (full history, bisa >1 GB dan lama)..."
        git clone https://github.com/void-linux/void-packages "$VP"
    fi

    local arch ok_count=0 fail_count=0 skip_count=0
    for arch in "${ALL[@]}"; do
        local mdir="$VP/masterdir-$arch"
        if [ -d "$mdir" ]; then
            info "masterdir-$arch sudah ada — dilewati"
            skip_count=$((skip_count+1)); continue
        fi
        info "binary-bootstrap untuk $arch ..."
        if (cd "$VP" && ./xbps-src -A "$arch" binary-bootstrap); then
            ok "masterdir-$arch siap"; ok_count=$((ok_count+1))
        else
            warn "masterdir-$arch gagal di-bootstrap"; fail_count=$((fail_count+1))
        fi
    done

    local conf="$VP/etc/conf"
    if grep -q "^XBPS_ALLOW_RESTRICTED=yes" "$conf" 2>/dev/null; then
        ok "XBPS_ALLOW_RESTRICTED=yes sudah aktif"
    else
        mkdir -p "$VP/etc"
        if [ -s "$conf" ] && [ -n "$(tail -c1 "$conf")" ]; then echo >> "$conf"; fi
        echo "XBPS_ALLOW_RESTRICTED=yes" >> "$conf"
        ok "XBPS_ALLOW_RESTRICTED=yes diaktifkan di $conf"
    fi

    info "ringkasan setup: $ok_count dibuat, $skip_count sudah ada, $fail_count gagal"
    [ "$fail_count" -gt 0 ] && warn "beberapa arsitektur gagal di-bootstrap (ulangi: tools --setup)"

    # prep-cross: qemu + cross-toolchain verification. Best-effort.
    info "Tahap prep-cross (qemu + cross-toolchain)..."
    cmd_prep_cross || warn "prep-cross sebagian gagal — build cross mungkin akan gagal"

    return $([ "$fail_count" -eq 0 ] && echo 0 || echo 1)
}

# NEW: siapkan environment untuk cross-compile (qemu + cross-toolchain).
# Idempoten; aman dijalankan berulang kali.
cmd_prep_cross(){
    [ -d "$VP/.git" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    local rc=0

    # 1. QEMU user-mode
    info "Cek qemu-user-static (binfmt_misc)..."
    local qemu_missing=()
    for arch in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
        qemu_available_for "$arch" || qemu_missing+=("$arch")
    done
    if [ ${#qemu_missing[@]} -gt 0 ]; then
        warn "qemu-user-static tidak aktif untuk: ${qemu_missing[*]}"
        cat >&2 <<'EOF'
  → Install & aktifkan:
      sudo xbps-install -S qemu-user-static
      sudo xbps-reconfigure -f qemu-user-static
      sudo modprobe binfmt_misc 2>/dev/null || true
      sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
      ls /proc/sys/fs/binfmt_misc/ | grep -E 'aarch64|arm'
EOF
        rc=1
    else
        ok "qemu-user-static aktif"
    fi

    # 2. Build cross-vpkg-dummy (placeholder internal xbps-src)
    info "Build cross-vpkg-dummy (placeholder untuk mekanisme cross)..."
    if (cd "$VP" && ./xbps-src -A "$HOST_ARCH" pkg cross-vpkg-dummy); then
        ok "cross-vpkg-dummy selesai"
    else
        warn "cross-vpkg-dummy gagal — cross compile tidak akan jalan"
        rc=1
    fi

    # 3. Verifikasi cross-toolchain tersedia di repo host
    info "Verifikasi cross-toolchain di repo host (xbps-query -R)..."
    local target pkg
    for target in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
        pkg=$(cross_pkg_for "$target") || continue
        if xbps-query -R "$pkg" >/dev/null 2>&1; then
            ok "$target → $pkg (tersedia di repo)"
        else
            warn "$target → $pkg (TIDAK di repo — cross-compile mungkin gagal)"
            warn "  → cek manual: xbps-query -R $pkg"
            rc=1
        fi
    done

    [ "$rc" -eq 0 ] && ok "prep-cross: semua siap" || warn "prep-cross: beberapa item belum siap"
    return $rc
}

# NEW: diagnosa environment tanpa build. Berguna saat debug cross-compile.
cmd_doctor(){
    [ -d "$VP/.git" ] || { err "void-packages belum di-setup"; return 1; }
    {
        echo "=== Host ==="
        echo "HOST_ARCH   = $HOST_ARCH"
        echo "REPO_DIR    = $REPO_DIR"
        echo "VP          = $VP"
        echo "xbps-src    = $([ -x "$VP/xbps-src" ] && echo ✓ atau && echo ✗) $VP/xbps-src"
        echo ""

        echo "=== QEMU user-mode (binfmt_misc) ==="
        if ls /proc/sys/fs/binfmt_misc/qemu-* >/dev/null 2>&1; then
            ls /proc/sys/fs/binfmt_misc/qemu-* 2>/dev/null | xargs -n1 basename 2>/dev/null | sed 's/^/  ✓ /'
        else
            echo "  ✗ Tidak ada handler qemu-* (install: sudo xbps-install -S qemu-user-static)"
        fi
        echo ""

        echo "=== Cross-toolchain di repo host (xbps-query -R) ==="
        local target pkg mark
        for target in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
            pkg=$(cross_pkg_for "$target") || { echo "  ? $target → (tanpa triplet)"; continue; }
            if xbps-query -R "$pkg" >/dev/null 2>&1; then mark="✓"; else mark="✗"; fi
            printf '  %s %-14s → %s\n' "$mark" "$target" "$pkg"
        done
        echo ""

        echo "=== Masterdir terdaftar ==="
        local mdir
        for target in "${ALL[@]}"; do
            mdir="$VP/masterdir-$target"
            if [ -d "$mdir" ]; then printf '  ✓ %s\n' "$target"
            else printf '  ✗ %s (belum di-bootstrap)\n' "$target"; fi
        done
        echo ""

        echo "=== Repo config di masterdir-$HOST_ARCH ==="
        if [ -d "$VP/masterdir-$HOST_ARCH/etc/xbps.d" ]; then
            for f in "$VP/masterdir-$HOST_ARCH/etc/xbps.d/"*.conf; do
                [ -f "$f" ] || continue
                printf '  %s:\n' "$(basename "$f")"
                sed 's/^/    /' "$f"
            done
        else
            echo "  (tidak ditemukan)"
        fi
        echo ""

        echo "=== cross-vpkg-dummy ==="
        if ls "$VP"/hostdir/binpkgs/cross-vpkg-dummy*.xbps >/dev/null 2>&1; then
            ls "$VP"/hostdir/binpkgs/cross-vpkg-dummy*.xbps | sed 's/^/  ✓ /'
        else
            echo "  ✗ Belum dibuild (jalankan: tools --prep-cross)"
        fi
    } >&2
}

ensure_env(){
    if [ -d "$VP/.git" ] && [ -d "$VP/masterdir-$HOST_ARCH" ] \
       && grep -q "^XBPS_ALLOW_RESTRICTED=yes" "$VP/etc/conf" 2>/dev/null; then
        return 0
    fi
    cmd_setup || warn "setup belum sempurna — lanjut dengan yang ada"
    return 0
}

cmd_sync(){
    [ -d "$VP/.git" ] || cmd_setup || warn "setup belum sempurna — lanjut dengan yang ada"
    fix_revert
    info "git pull void-packages..."
    (cd "$VP" && git pull --ff-only) || warn "pull gagal, lanjut dengan yang ada"
    _staged_prune
    local n=0 d name
    for d in "$TPL"/*/; do
        name=$(basename "$d"); [ -f "$d/template" ] || continue
        pkg_safe "$name" || { warn "sync: nama tidak aman, dilewati: $name"; continue; }
        if ! diff -rq "$d" "$VP/srcpkgs/$name" >/dev/null 2>&1; then
            rm -rf "${VP:?}/srcpkgs/$name"; cp -a "$d" "$VP/srcpkgs/$name"
            info "sync: $name"; n=$((n+1))
        fi
        _staged_add "$name"
    done
    fix_run_all
    ok "$n template disinkronkan"
}

cmd_update(){
    if [ ! -d "$VP" ] || [ ! -x "$VP/xbps-src" ]; then
        err "update: void-packages belum di-setup. Jalankan: tools --setup"
        return 1
    fi
    local arch n=0 bad=0
    for arch in "${ALL[@]}"; do
        [ -d "$VP/masterdir-$arch" ] || continue
        info "bootstrap-update untuk $arch ..."
        if (cd "$VP" && ./xbps-src -A "$arch" bootstrap-update); then n=$((n+1))
        else warn "bootstrap-update $arch gagal"; bad=$((bad+1)); fi
    done
    [ $((n + bad)) -eq 0 ] && { err "update: belum ada masterdir"; return 1; }
    info "ringkasan update: $n berhasil, $bad gagal"
    [ "$bad" -eq 0 ]
}

cmd_clean(){
    [ -d "$VP" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    local arch n=0 bad=0
    info "Menjalankan xbps-src clean (masterdir default)..."
    if (cd "$VP" && ./xbps-src clean); then ok "clean default selesai"; n=$((n+1))
    else warn "clean default gagal"; bad=$((bad+1)); fi
    for arch in "${ALL[@]}"; do
        [ -d "$VP/masterdir-$arch" ] || continue
        [ "$arch" = "$HOST_ARCH" ] && continue
        info "clean masterdir-$arch ..."
        if (cd "$VP" && ./xbps-src -A "$arch" clean); then ok "clean $arch selesai"; n=$((n+1))
        else warn "clean $arch gagal"; bad=$((bad+1)); fi
    done
    ok "clean selesai: $n berhasil, $bad gagal"
    [ "$bad" -eq 0 ]
}

cmd_zap(){
    [ -d "$VP" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    local ans=""
    case "${1:-}" in
        -y|--yes) ;;
        *) warn "zap menghapus SEMUA masterdir; bootstrap ulang butuh waktu lama."
           read -rp "Lanjut zap? [y/N] " ans || ans=""
           [[ ${ans,,} == y* ]] || { info "zap dibatalkan"; return 1; } ;;
    esac
    local arch n=0 bad=0
    info "Menjalankan xbps-src zap (default)..."
    if (cd "$VP" && ./xbps-src zap); then ok "zap default selesai"; n=$((n+1))
    else warn "zap default gagal"; bad=$((bad+1)); fi
    for arch in "${ALL[@]}"; do
        [ -d "$VP/masterdir-$arch" ] || continue
        [ "$arch" = "$HOST_ARCH" ] && continue
        info "zap masterdir-$arch ..."
        if (cd "$VP" && ./xbps-src -A "$arch" zap); then ok "zap $arch selesai"; n=$((n+1))
        else warn "zap $arch gagal"; bad=$((bad+1)); fi
    done
    ok "zap selesai: $n berhasil, $bad gagal"
    warn "Jalankan tools --setup untuk membuat masterdir lagi"
    [ "$bad" -eq 0 ]
}

# Hapus TOTAL void-packages (clone git + semua masterdir + hostdir/binpkgs).
# BUKAN `zap` — zap hanya hapus masterdir dan tetap simpan clone.
# Konfirmasi dulu (EOF = tidak); `-y`/`--yes` melewati pertanyaan.
# pkg-template/ TIDAK terpengaruh (di luar void-packages).
cmd_remove_vp(){
    local ans=""
    case "${1:-}" in
        -y|--yes) ;;
        *)
            if [ ! -d "$VP" ]; then
                info "void-packages tidak ada (sudah bersih)"
                return 0
            fi
            # Tampilkan info destruktif sebelum konfirmasi
            local sz="?" mdcount=0
            command -v du >/dev/null 2>&1 && sz=$(du -sh "$VP" 2>/dev/null | cut -f1) || true
            mdcount=$(find "$VP" -maxdepth 1 -name 'masterdir*' -type d 2>/dev/null | wc -l)
            warn "Hapus TOTAL void-packages?"
            warn "  Path         : $VP"
            warn "  Ukuran       : ~$sz"
            warn "  Masterdir    : $mdcount ditemukan (default + masterdir-<arch>)"
            warn "  Yang hilang  : clone git, semua masterdir, hostdir/binpkgs"
            warn "  Yang aman    : pkg-template/ (di luar void-packages)"
            read -rp "Lanjut hapus? [y/N] " ans || ans=""
            [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
            ;;
    esac

    if [ ! -d "$VP" ]; then
        info "void-packages tidak ada (sudah bersih)"
        return 0
    fi

    # Guard: jangan pernah rm -rf path kosong atau root
    [ -n "$VP" ] && [ "$VP" != "/" ] || die "VP path tidak valid: '$VP'"

    info "Menghapus $VP (bisa lama untuk disk lambat)..."
    # masterdir chroot sering punya file read-only / uid aneh dari xbps-src.
    # chmod dulu supaya rm -rf tidak gagal di tengah jalan.
    chmod -R u+w "$VP" 2>/dev/null || true

    if rm -rf "${VP:?}"; then
        ok "void-packages dihapus total"
    else
        die "gagal menghapus $VP — cek permission: ls -la \"$(dirname "$VP")\""
    fi
    warn "Untuk mulai lagi: tools --setup"
    return 0
}

_staged_file(){ printf '%s\n' "$VP/.git/t4n-staged"; }
_staged_add(){
    local f; [ -d "$VP/.git" ] || return 0
    f=$(_staged_file)
    grep -qxF -- "$1" "$f" 2>/dev/null || printf '%s\n' "$1" >> "$f"
    return 0
}
_staged_prune(){
    local f keep name; f=$(_staged_file); [ -f "$f" ] || return 0
    keep=$(mktemp)
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        if pkg_safe "$name" && [ ! -f "$TPL/$name/template" ]; then
            if git -C "$VP" ls-files --error-unmatch -- "srcpkgs/$name/template" >/dev/null 2>&1; then
                local bk
                bk="$VP/.git/t4n-staged-backup-$(date +%Y%m%d-%H%M%S)-$name.patch"
                git -C "$VP" diff -- "srcpkgs/$name" > "$bk" 2>/dev/null || true
                warn "sync: $name tak ada lagi di pkg-template → dipulihkan"
                [ -s "$bk" ] && info "sync: cadangan diff: $bk"
                git -C "$VP" checkout -- "srcpkgs/$name" \
                  && git -C "$VP" clean -fdq -- "srcpkgs/$name" \
                  || warn "sync: gagal memulihkan srcpkgs/$name"
            else
                rm -rf "${VP:?}/srcpkgs/$name"
                info "sync: $name tak ada lagi di pkg-template → dibersihkan"
            fi
        else
            printf '%s\n' "$name" >> "$keep"
        fi
    done < "$f"
    mv "$keep" "$f"
}

tpl_stage_copy(){
    pkg_safe "$1" || die "tpl_stage_copy: nama paket tidak aman: '$1'"
    [ -f "$TPL/$1/template" ] || die "tpl_stage_copy: template tidak ada: $1"
    rm -rf "${VP:?}/srcpkgs/$1"; cp -a "$TPL/$1" "$VP/srcpkgs/$1"
    _staged_add "$1"; return 0
}

tpl_stage(){
    pkg_safe "$1" || die "tpl_stage: nama paket tidak aman: '$1'"
    [ -f "$TPL/$1/template" ] || die "tpl_stage: template tidak ada: $1"
    tpl_stage_copy "$1"
    fix_run "$1" build "${2:-$HOST_ARCH}"
}

_fix_sha(){
	if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
	elif command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | cut -d' ' -f1
	fi
}
_fix_trust_file(){ printf '%s\n' "$VP/.git/t4n-fix-trusted"; }
_fix_trusted(){
	local pkg="$1" fix="$2" h ans="" f
	[ "${T4N_TRUST_FIX:-0}" = 1 ] && return 0
	h=$(_fix_sha "$fix")
	[ -n "$h" ] || { warn "FIX: sha256sum/shasum tidak ada — $pkg tidak terverifikasi (T4N_TRUST_FIX=1 untuk melewati)"; return 1; }
	f=$(_fix_trust_file)
	if grep -qxF -- "$h $pkg" "$f" 2>/dev/null; then return 0; fi
	warn "FIX: $pkg/FIX.sh belum dipercaya (sha256 ${h:0:16}…). Skrip ini jalan di host Anda — tinjau: $TPL/$pkg/FIX.sh"
	read -rp "Jalankan dan percayai versi ini? [y/N] " ans || ans=""
	[[ ${ans,,} == y* ]] || return 1
	[ -d "$VP/.git" ] && printf '%s %s\n' "$h" "$pkg" >> "$f"
	return 0
}
_fix_scrub(){
	local v
	for v in $(compgen -e); do
		case "$v" in *TOKEN*|*SECRET*|*KEY*|*PASSWORD*|*PASSPHRASE*) printf '%s\n%s\n' -u "$v" ;; esac
	done
}

# FIX.sh per-arch (dari iterasi sebelumnya). T4N_TARGET_ARCH diteruskan.
fix_run(){
	local pkg="$1" phase="${2:-build}" target_arch="${3:-$HOST_ARCH}"
	local t="$TPL/$1/template" fix="$VP/srcpkgs/$1/FIX.sh" v rv rc=0 scrub=()
	[ -f "$fix" ] || return 0
	_fix_trusted "$pkg" "$fix" || { err "FIX: $pkg/FIX.sh tidak dijalankan (belum dipercaya)"; return 1; }
	v=$(tpl_field "$t" version); rv=$(tpl_field "$t" revision)
	info "FIX: $pkg → FIX.sh ($phase, target=$target_arch, host=$HOST_ARCH)"
	chmod +x "$fix" 2>/dev/null || true
	mapfile -t scrub < <(_fix_scrub)
	( cd "$VP/srcpkgs/$pkg" && \
	  env ${scrub[@]+"${scrub[@]}"} \
	  T4N_PKG="$pkg" T4N_VERSION="$v" T4N_REVISION="${rv:-1}" T4N_PHASE="$phase" \
	  T4N_VP="$VP" T4N_TPL="$TPL" T4N_REPO="$REPO_DIR" \
	  T4N_HOST_ARCH="$HOST_ARCH" T4N_TARGET_ARCH="$target_arch" \
	  ./FIX.sh ) || rc=$?
	if [ "$rc" -eq 0 ]; then ok "FIX: $pkg ($target_arch) selesai"; return 0; fi
	err "FIX: $pkg ($target_arch) gagal (exit $rc)"
	return 1
}

fix_revert(){
	local f bk
	[ -d "$VP/.git" ] || return 0
	for f in ${FIX_MUTABLE[@]+"${FIX_MUTABLE[@]}"}; do
		[ -e "$VP/$f" ] || continue
		git -C "$VP" diff --quiet -- "$f" 2>/dev/null && continue
		bk="$VP/.git/t4n-fix-backup-$(date +%Y%m%d-%H%M%S)-${f//\//_}.patch"
		git -C "$VP" diff -- "$f" > "$bk" 2>/dev/null || true
		git -C "$VP" checkout -- "$f" 2>/dev/null \
			&& info "FIX: $f dipulihkan ke upstream (cadangan diff: $bk)" \
			|| warn "FIX: gagal memulihkan $f"
	done
	return 0
}

fix_run_all(){
	local d name n=0 bad=0 arch sup=()
	for d in "$TPL"/*/; do
		name=$(basename "$d")
		[ -f "$d/template" ] || continue
		pkg_safe "$name" || continue
		[ -f "$VP/srcpkgs/$name/FIX.sh" ] || continue
		mapfile -t sup < <(tpl_supported "$name")
		[ ${#sup[@]} -gt 0 ] || { warn "FIX: $name tidak punya archs — skip"; continue; }
		for arch in "${sup[@]}"; do
			if fix_run "$name" sync "$arch"; then n=$((n+1)); else bad=$((bad+1)); fi
		done
	done
	[ "$bad" -eq 0 ] || warn "FIX: $bad run (pkg×arch) gagal saat sync"
	[ "$n" -eq 0 ] || ok "FIX: $n run (pkg×arch) dijalankan"
	return 0
}

flags_for(){
    local target="$1"
    in_list "${ALL[*]}" "$target" || die "flags_for: '$target' bukan arsitektur valid"

    local hb="${HOST_ARCH%-musl}" tb="${target%-musl}"
    local hl=glibc tl=glibc hm f=()
    [[ $HOST_ARCH == *-musl ]] && hl=musl
    [[ $target    == *-musl ]] && tl=musl
    hm="$hb"; [ "$tl" = musl ] && hm="${hb}-musl"

    if [ "$target" = "$HOST_ARCH" ]; then
        :
    elif [ "$tb" = "$hb" ]; then
        f+=(-A "$target")
    elif [ "$tb" = i686 ] && [ "$hb" = x86_64 ] && [ "$hl" = "$tl" ]; then
        f+=(-A i686)
    else
        if [ "$hl" != "$tl" ]; then f+=(-A "$hm"); fi
        f+=(-a "$target")
    fi

    if [ ${#f[@]} -gt 0 ]; then printf '%s\n' "${f[@]}"; fi
    return 0
}

clean_arch_builddir(){
    local target="$1" pkg="$2" f=() md
    mapfile -t f < <(flags_for "$target")
    md="$(masterdir_for_target "$target")"
    info "clean builddir $pkg untuk $target (masterdir-$md)..."
    if [ "$md" = "$HOST_ARCH" ]; then
        (cd "$VP" && ./xbps-src ${f[@]+"${f[@]}"} clean "$pkg") || warn "clean $pkg gagal"
    else
        (cd "$VP" && ./xbps-src -A "$md" ${f[@]+"${f[@]}"} clean "$pkg") || warn "clean $pkg gagal"
    fi
    return 0
}