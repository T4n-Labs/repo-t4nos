# Environment build: clone, bootstrap, sync template, flag xbps-src.

cmd_setup(){
    # 1. Clone atau update void-packages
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

    # 2. Bootstrap semua 9 arsitektur
    local arch ok_count=0 fail_count=0 skip_count=0
    for arch in "${ALL[@]}"; do
        local mdir="$VP/masterdir-$arch"
        if [ -d "$mdir" ]; then
            info "masterdir-$arch sudah ada — dilewati"
            skip_count=$((skip_count+1))
            continue
        fi
        info "binary-bootstrap untuk $arch ..."
        if (cd "$VP" && ./xbps-src -A "$arch" binary-bootstrap); then
            ok "masterdir-$arch siap"
            ok_count=$((ok_count+1))
        else
            warn "masterdir-$arch gagal di-bootstrap"
            fail_count=$((fail_count+1))
        fi
    done

    # 3. Enable restricted packages (idempoten; aman bila etc/conf tak berakhir newline)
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
    if [ "$fail_count" -gt 0 ]; then
        warn "beberapa arsitektur gagal di-bootstrap (ulangi: tools --setup)"
        return 1
    fi
    return 0
}

# Dipakai -b / -f: setup PENUH (9 masterdir) hanya lewat `tools -s`. Di sini cukup bila
# clone + masterdir host + restricted sudah ada; sisanya di-bootstrap xbps-src saat -A dipakai.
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
    if [ $((n + bad)) -eq 0 ]; then
        err "update: belum ada masterdir. Jalankan: tools --setup"; return 1
    fi
    info "ringkasan update: $n berhasil, $bad gagal"
    [ "$bad" -eq 0 ]
}

cmd_clean(){
    [ -d "$VP" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    
    info "Menjalankan xbps-src clean..."
    if (cd "$VP" && ./xbps-src clean); then
        ok "clean selesai — build artifacts dibersihkan"
    else
        die "clean gagal"
    fi
}

# zap MENGHAPUS masterdir bawaan (host) — bootstrap ulang lama. Konfirmasi dulu (EOF = tidak);
# `-y`/`--yes` melewati pertanyaan.
cmd_zap(){
    [ -d "$VP" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    local ans=""
    case "${1:-}" in
        -y|--yes) ;;
        *) warn "zap menghapus masterdir bawaan (host $HOST_ARCH); bootstrap ulang butuh waktu lama."
           read -rp "Lanjut zap? [y/N] " ans || ans=""
           [[ ${ans,,} == y* ]] || { info "zap dibatalkan"; return 1; } ;;
    esac
    info "Menjalankan xbps-src zap..."
    if (cd "$VP" && ./xbps-src zap); then
        ok "zap selesai — masterdir dihapus"
        warn "Jalankan tools --setup untuk membuat masterdir lagi"
    else
        die "zap gagal"
    fi
}

# Daftar nama yang pernah kita salin ke $VP/srcpkgs (di dalam .git → tidak mengotori
# `git status`). Dipakai untuk membersihkan salinan template yang sudah dihapus dari
# pkg-template/. Pelacakan dimulai sejak sync/stage pertama dengan versi ini.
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
                # ada di upstream Void: pulihkan resep resmi, buang sisa berkas kita
                git -C "$VP" checkout -- "srcpkgs/$name" \
                  && git -C "$VP" clean -fdq -- "srcpkgs/$name" \
                  && info "sync: $name tak ada lagi di pkg-template → dipulihkan dari void-packages" \
                  || warn "sync: gagal memulihkan srcpkgs/$name"
            else
                rm -rf "${VP:?}/srcpkgs/$name"
                info "sync: $name tak ada lagi di pkg-template → salinan dibersihkan"
            fi
        else
            printf '%s\n' "$name" >> "$keep"
        fi
    done < "$f"
    mv "$keep" "$f"
}

tpl_stage(){
    pkg_safe "$1" || die "tpl_stage: nama paket tidak aman: '$1'"
    [ -f "$TPL/$1/template" ] || die "tpl_stage: template tidak ada: $1"
    rm -rf "${VP:?}/srcpkgs/$1"; cp -a "$TPL/$1" "$VP/srcpkgs/$1"
    _staged_add "$1"
    fix_run "$1" || return 1
}

# ---- FIX.sh: hook per-paket -------------------------------------------------
# pkg-template/<pkg>/FIX.sh dijalankan SEKALI di host, setelah template disalin,
# sebelum xbps-src pkg. CWD = $VP/srcpkgs/<pkg>. Wajib idempoten.
# KEAMANAN: FIX.sh berasal dari pkg-template (kontributor) tetapi jalan LANGSUNG di host
# developer (tidak di chroot xbps-src, tidak pernah di CI). Karena itu hanya dijalankan
# bila sha256-nya sudah dipercaya: ditanya sekali per versi isi (tersimpan di
# $VP/.git/t4n-fix-trusted); isi berubah → ditanya lagi. T4N_TRUST_FIX=1 melewati (tidak disimpan).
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
	[ -n "$h" ] || { warn "FIX: sha256sum/shasum tidak ada — $pkg tidak bisa diverifikasi (T4N_TRUST_FIX=1 untuk melewati)"; return 1; }
	f=$(_fix_trust_file)
	if grep -qxF -- "$h $pkg" "$f" 2>/dev/null; then return 0; fi
	warn "FIX: $pkg/FIX.sh belum dipercaya (sha256 ${h:0:16}…). Skrip ini jalan di host Anda — tinjau dulu: $TPL/$pkg/FIX.sh"
	read -rp "Jalankan dan percayai versi ini? [y/N] " ans || ans=""
	[[ ${ans,,} == y* ]] || return 1
	[ -d "$VP/.git" ] && printf '%s %s\n' "$h" "$pkg" >> "$f"
	return 0
}

# Argumen `env -u NAMA` untuk semua variabel yang tampak rahasia — FIX.sh tidak perlu melihatnya.
_fix_scrub(){
	local v
	for v in $(compgen -e); do
		case "$v" in *TOKEN*|*SECRET*|*KEY*|*PASSWORD*|*PASSPHRASE*) printf '%s\n%s\n' -u "$v" ;; esac
	done
}

fix_run(){
	local pkg="$1" phase="${2:-build}" t="$TPL/$1/template" fix="$VP/srcpkgs/$1/FIX.sh" v rv rc=0 scrub=()
	[ -f "$fix" ] || return 0
	_fix_trusted "$pkg" "$fix" || { err "FIX: $pkg/FIX.sh tidak dijalankan (belum dipercaya)"; return 1; }
	v=$(tpl_field "$t" version); rv=$(tpl_field "$t" revision)
	info "FIX: $pkg → FIX.sh ($phase)"
	chmod +x "$fix" 2>/dev/null || true
	mapfile -t scrub < <(_fix_scrub)
	( cd "$VP/srcpkgs/$pkg" && \
	  env ${scrub[@]+"${scrub[@]}"} \
	  T4N_PKG="$pkg" T4N_VERSION="$v" T4N_REVISION="${rv:-1}" T4N_PHASE="$phase" \
	  T4N_VP="$VP" T4N_TPL="$TPL" T4N_REPO="$REPO_DIR" \
	  T4N_HOST_ARCH="$HOST_ARCH" ./FIX.sh ) || rc=$?
	if [ "$rc" -eq 0 ]; then ok "FIX: $pkg selesai"; return 0; fi
	err "FIX: $pkg gagal (exit $rc)"
	return 1
}

# Pulihkan file yang dimutasi FIX.sh ke kondisi upstream sebelum pull.
fix_revert(){
	local f bk
	[ -d "$VP/.git" ] || return 0
	for f in ${FIX_MUTABLE[@]+"${FIX_MUTABLE[@]}"}; do
		[ -f "$VP/$f" ] || continue
		git -C "$VP" diff --quiet -- "$f" 2>/dev/null && continue
		# jangan buang diam-diam: simpan diff (bisa berisi edit manual Anda, bukan hanya FIX.sh)
		bk="$VP/.git/t4n-fix-backup-$(date +%Y%m%d-%H%M%S)-${f//\//_}.patch"
		git -C "$VP" diff -- "$f" > "$bk" 2>/dev/null || true
		git -C "$VP" checkout -- "$f" 2>/dev/null \
			&& info "FIX: $f dipulihkan ke upstream (cadangan diff: $bk)" \
			|| warn "FIX: gagal memulihkan $f"
	done
	return 0
}

# Pasca-sync: setelah fix_revert pohon pristine, SEMUA mutasi harus di-apply
# ulang — bukan cuma paket yang template-nya berubah. Selalu return 0.
fix_run_all(){
	local d name n=0 bad=0
	for d in "$TPL"/*/; do
		name=$(basename "$d")
		[ -f "$d/template" ] || continue
		pkg_safe "$name" || continue
		[ -f "$VP/srcpkgs/$name/FIX.sh" ] || continue
		if fix_run "$name" sync; then n=$((n+1)); else bad=$((bad+1)); fi
	done
	[ "$bad" -eq 0 ] || warn "FIX: $bad script gagal saat sync — paket itu di-skip saat build"
	[ "$n" -eq 0 ] || ok "FIX: $n script dijalankan"
	return 0
}

# flags_for <arsitektur-target>
#   -A = masterdir/host, -a = target cross (STRING PENUH, termasuk -musl)
flags_for(){
    local target="$1"
    in_list "${ALL[*]}" "$target" || die "flags_for: '$target' bukan arsitektur valid"

    local hb="${HOST_ARCH%-musl}" tb="${target%-musl}"
    local hl=glibc tl=glibc hm f=()
    if [[ $HOST_ARCH == *-musl ]]; then hl=musl; fi
    if [[ $target    == *-musl ]]; then tl=musl; fi
    # masterdir host dengan libc target. glibc TIDAK punya suffix.
    hm="$hb"
    if [ "$tl" = musl ]; then hm="${hb}-musl"; fi

    if [ "$target" = "$HOST_ARCH" ]; then
        :                                       # identik → native, tanpa flag
    elif [ "$tb" = "$hb" ]; then
        f+=(-A "$target")                       # base sama, libc beda
    elif [ "$tb" = i686 ] && [ "$hb" = x86_64 ] && [ "$hl" = "$tl" ]; then
        f+=(-A i686)                            # native 32-bit (cara resmi Void)
    else
        if [ "$hl" != "$tl" ]; then f+=(-A "$hm"); fi
        f+=(-a "$target")                       # PENUH: armv6l-musl, bukan armv6l
    fi

    if [ ${#f[@]} -gt 0 ]; then printf '%s\n' "${f[@]}"; fi
    return 0
}