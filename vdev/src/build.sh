# Menu paket dan arsitektur. Semua tampilan ke STDERR; hanya pilihan ke STDOUT.

menu_pkg(){
    local per=18 cols=3
    local all=() d
    [ -d "$TPL" ] || die "folder template tidak ada: $TPL"
    for d in "$TPL"/*/; do
        [ -f "$d/template" ] || continue
        all+=("$(basename "$d")")
    done
    local total=${#all[@]}
    [ "$total" -gt 0 ] || die "tidak ada template di $TPL"

    local pages=$(( (total + per - 1) / per )) page=0
    local start count rows r c li gi colw maxlen cell ans tok sel out

    while :; do
        start=$(( page * per ))
        count=$(( total - start )); [ "$count" -le "$per" ] || count=$per
        rows=$(( (count + cols - 1) / cols ))
        maxlen=0
        for (( li=0; li<count; li++ )); do
            [ ${#all[$((start+li))]} -le "$maxlen" ] || maxlen=${#all[$((start+li))]}
        done
        colw=$(( maxlen + 8 ))

        printf '[+] Template: %d total — halaman %d/%d\n' "$total" "$((page+1))" "$pages" >&2
        for (( r=0; r<rows; r++ )); do
            for (( c=0; c<cols; c++ )); do
                li=$(( c * rows + r ))
                [ "$li" -lt "$count" ] || continue
                gi=$(( start + li ))
                cell="[$((gi+1))] ${all[$gi]}"
                printf '%-*s' "$colw" "$cell" >&2
            done
            printf '\n' >&2
        done

        if ! read -rp "[?] Nomor (pisah spasi) / nama paket / n p q: " ans; then
            die "stdin ditutup — gunakan: tools -b <pkg> -a all"
        fi
        case "$ans" in
            q|Q) die "dibatalkan" ;;
            n|N) page=$(( (page + 1) % pages )); continue ;;
            p|P) page=$(( (page - 1 + pages) % pages )); continue ;;
            "")  die "tidak ada package dipilih" ;;
        esac

        out=""
        for tok in $ans; do
            if [[ $tok =~ ^[0-9]+$ ]]; then
                if [ ${#tok} -le 6 ] && [ "$((10#$tok))" -ge 1 ] && [ "$((10#$tok))" -le "$total" ]; then
                    sel="${all[$((10#$tok - 1))]}"
                else
                    warn "nomor $tok di luar rentang 1..$total"; continue
                fi
            elif pkg_safe "$tok" && [ -f "$TPL/$tok/template" ]; then
                sel="$tok"
            else
                warn "tidak ada template: $tok"; continue
            fi
            in_list "$out" "$sel" || out="$out $sel"
        done
        if [ -n "$out" ]; then printf '%s\n' $out; return 0; fi
        warn "tidak ada pilihan valid, ulangi"
    done
}

menu_arch(){
    local pkg="$1" sup=() i a n def ch out=""
    mapfile -t sup < <(tpl_supported "$pkg")
    [ ${#sup[@]} -gt 0 ] || die "$pkg: tidak ada arsitektur yang didukung"

    echo "[+] Architecture — $pkg" >&2
    i=1
    for a in "${ALL[@]}"; do
        if in_list "${sup[*]}" "$a"; then printf '    [%d] %s\n' "$i" "$a" >&2; fi
        i=$((i+1))
    done
    printf '    [%d] all\n' "$(( ${#ALL[@]} + 1 ))" >&2

    if in_list "${sup[*]}" "$HOST_ARCH"; then def="$HOST_ARCH"; else def="${sup[0]}"; fi
    if ! read -rp "[?] Choose (pisah spasi, contoh: 1 3 6) [default: $def]: " ch; then
        info "stdin ditutup — pakai default: $def"; printf '%s\n' "$def"; return 0
    fi
    if [ -z "$ch" ]; then printf '%s\n' "$def"; return 0; fi

    local num
    for i in $ch; do
        num=""
        if [[ "$i" =~ ^[0-9]{1,6}$ ]]; then num=$((10#$i)); fi
        if { [ -n "$num" ] && [ "$num" -eq "$(( ${#ALL[@]} + 1 ))" ]; } || [ "$i" = all ]; then
            printf '%s\n' "${sup[@]}"; return 0
        fi
        if [ -n "$num" ] && [ "$num" -ge 1 ] && [ "$num" -le ${#ALL[@]} ]; then
            n="${ALL[$((num-1))]}"
            if in_list "${sup[*]}" "$n"; then
                in_list "$out" "$n" || out="$out $n"
            else
                warn "[$i] $n tidak didukung $pkg"
            fi
        elif in_list "${sup[*]}" "$i"; then
            in_list "$out" "$i" || out="$out $i"
        else
            warn "pilihan '$i' diabaikan"
        fi
    done
    [ -n "$out" ] || die "tidak ada arsitektur valid dipilih"
    printf '%s\n' $out
}

build_summary(){
    local pkg="$1" okl="$2" badl="$3" nok nbad
    nok=$(printf '%s' "$okl" | wc -w)
    nbad=$(printf '%s' "$badl" | wc -w)
    printf '\n' >&2
    printf '=== %s ===\n' "$pkg" >&2
    printf "${G}[+]${N} Success : %d Archs\n" "$nok" >&2
    printf "${G}[+]${N} %s\n" "${okl:-None}" >&2
    printf "${R}[-]${N} Failed : %d Archs\n" "$nbad" >&2
    printf "${R}[-]${N} %s\n" "${badl:-None}" >&2
}

# Preflight cross-compile: gagal cepat dengan pesan jelas sebelum xbps-src berjalan
_cross_preflight(){
    local pkg="$1" x="$2"

    # Native / native-32: tidak butuh cross-toolchain
    target_needs_cross "$x" || return 0

    local md; md="$(masterdir_for_target "$x")"
    if [ ! -d "$VP/masterdir-$md" ]; then
        err "$pkg/$x: masterdir-$md tidak ada — jalankan: tools --setup"
        return 1
    fi

    # Cross-toolchain harus tersedia di repo host
    local cpkg; cpkg="$(cross_pkg_for "$x" 2>/dev/null || true)"
    if [ -n "$cpkg" ] && ! xbps-query -R "$cpkg" >/dev/null 2>&1; then
        err "$pkg/$x: $cpkg TIDAK ada di repo host"
        err "  → cek: xbps-query -R $cpkg"
        err "  → diagnosa: tools --doctor"
        return 1
    fi

    # QEMU untuk arch ARM (aarch64/armv6l/armv7l — butuh exe_wrapper & binfmt_misc)
    if ! qemu_available_for "$x"; then
        err "$pkg/$x: qemu-user tidak aktif (binfmt_misc)"
        err "  → jalankan: tools --prep-cross"
        return 1
    fi

    return 0
}

_build_one_arch(){
    local pkg="$1" x="$2" mode="${3:-build}"
    local xflags=() f=() cmd=() tmp_log ok=0
    if [ "$mode" = force ]; then xflags=(-f); fi
    mapfile -t f < <(flags_for "$x")
    cmd=(./xbps-src ${xflags[@]+"${xflags[@]}"} ${f[@]+"${f[@]}"} pkg "$pkg")

    # Selalu bersihkan builddir sebelum build untuk mencegah kontaminasi silang
    info "Membersihkan cache build untuk $pkg ($x)..."
    clean_arch_builddir "$x" "$pkg"

    tmp_log=$(mktemp)
    if (cd "$VP" && "${cmd[@]}") 2>&1 | tee "$tmp_log"; then
        ok=1
    elif grep -q "ninja: error: loading 'build.ninja'" "$tmp_log" 2>/dev/null; then
        warn "build.ninja tidak ada untuk $pkg/$x — kemungkinan builddir kotor. Clean & retry..."
        clean_arch_builddir "$x" "$pkg"
        if (cd "$VP" && "${cmd[@]}") 2>&1 | tee -a "$tmp_log"; then ok=1; fi
    fi
    rm -f "$tmp_log"
    return $(( 1 - ok ))
}

_build_impl(){
    local mode="$1"; shift
    local verb=dibuild
    if [ "$mode" = force ]; then verb=di-force; fi
    local pkgs=() req=() r pkg sup want targets x
    local okl="" badl="" noarch=0 rc=0

    while [ $# -gt 0 ]; do
        case "$1" in
            -a|--arch) shift; while [ $# -gt 0 ] && [[ $1 != -* ]]; do req+=("$1"); shift; done ;;
            *) pkgs+=("$1"); shift ;;
        esac
    done

    if [ ${#pkgs[@]} -eq 0 ]; then mapfile -t pkgs < <(menu_pkg); fi
    [ ${#pkgs[@]} -gt 0 ] || die "tidak ada package"

    for pkg in "${pkgs[@]}"; do
        pkg_safe "$pkg" || die "nama paket tidak aman: '$pkg'"
        [ -f "$TPL/$pkg/template" ] || die "template tidak ada: $TPL/$pkg/template"
    done

    ensure_env

    for pkg in "${pkgs[@]}"; do
        mapfile -t sup < <(tpl_supported "$pkg")
        [ ${#sup[@]} -gt 0 ] || { warn "$pkg: archs kosong, skip"; continue; }

        want=()
        if [ ${#req[@]} -gt 0 ]; then
            for r in "${req[@]}"; do
                mapfile -t -O ${#want[@]} want < <(expand_archs "$r")
            done
        else
            mapfile -t want < <(menu_arch "$pkg")
        fi

        targets=()
        for x in "${want[@]}"; do
            in_list "${sup[*]}" "$x" || continue
            in_list "${targets[*]}" "$x" || targets+=("$x")
        done
        [ ${#targets[@]} -gt 0 ] || { warn "$pkg: tidak ada irisan arch, skip"; continue; }

        info "$pkg support : ${sup[*]}"
        info "$pkg $verb : ${targets[*]}"

        okl=""; badl=""; noarch=0
        if tpl_is_noarch "$pkg"; then
            noarch=1
            info "$pkg noarch — satu build untuk ${#targets[@]} tag"
        fi

        for x in "${targets[@]}"; do
            if [ "$noarch" = 1 ] && [ "$x" != "${targets[0]}" ]; then continue; fi

            if ! _cross_preflight "$pkg" "$x"; then
                if [ "$noarch" = 1 ]; then badl="${targets[*]}"; else badl="$badl $x"; fi
                rc=1; continue
            fi

            # Reset salinan template dari pkg-template di setiap iterasi arch
            # agar mutasi FIX.sh tidak bocor antar arsitektur (misal ke i686)
            if ! tpl_stage_copy "$pkg"; then
                err "$pkg/$x: staging template gagal — skip arch ini"
                if [ "$noarch" = 1 ]; then badl="${targets[*]}"; else badl="$badl $x"; fi
                rc=1; continue
            fi

            if ! fix_run "$pkg" build "$x"; then
                err "FIX: $pkg/$x gagal — skip arch ini"
                if [ "$noarch" = 1 ]; then badl="${targets[*]}"; else badl="$badl $x"; fi
                rc=1; continue
            fi

            info "Building: $pkg ($x) → flags: $(flags_for "$x" | tr '\n' ' ')"
            if _build_one_arch "$pkg" "$x" "$mode"; then
                ok "$pkg $x → $VP/hostdir/binpkgs/"
                if [ "$noarch" = 1 ]; then okl="${targets[*]}"; else okl="$okl $x"; fi
            else
                err "gagal: $pkg $x — lanjut ke arsitektur berikutnya"
                if [ "$noarch" = 1 ]; then badl="${targets[*]}"; else badl="$badl $x"; fi
                rc=1
            fi
        done

        build_summary "$pkg" "${okl# }" "${badl# }"
    done

    return $rc
}

cmd_build(){ _build_impl build "$@"; }
cmd_force(){ _build_impl force "$@"; }