# Rollback + Yank: operasi turun versi / hapus versi dari release.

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

# === Helper: kandidat rollback (versi < current) dari git + release ===
_gather_lower_versions(){
    local pkg="$1" cur="$2" GT="$3"
    local -a raw=()
    local tpl_rel="pkg-template/$pkg/template"
    local commit content v r item fn vv tag

    if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        while IFS= read -r commit; do
            content=$(git -C "$REPO_DIR" show "${commit}:${tpl_rel}" 2>/dev/null) || continue
            v=$(printf '%s\n' "$content" | sed -n 's/^version=//p' | head -1)
            r=$(printf '%s\n' "$content" | sed -n 's/^revision=//p' | head -1)
            [ -n "$v" ] || continue
            item="${v}_${r:-1}"
            in_list "${raw[*]}" "$item" || raw+=("$item")
        done < <(git -C "$REPO_DIR" log --format="%H" -n 30 -- "$tpl_rel" 2>/dev/null)
    fi

    local -a check_tags=()
    if [ -f "$TPL/$pkg/template" ]; then
        mapfile -t check_tags < <(tpl_supported "$pkg")
    else
        check_tags=("${ALL[@]}")
    fi
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        for tag in "${check_tags[@]}"; do
            gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1 || continue
            while IFS= read -r fn; do
                if [[ "$fn" =~ ^${pkg}-(.+_([0-9]+))\.([^.]+)\.xbps$ ]]; then
                    vv="${BASH_REMATCH[1]}"
                    in_list "${raw[*]}" "$vv" || raw+=("$vv")
                fi
            done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
        done
    fi

    local o r2
    for item in "${raw[@]}"; do
        [ "$item" = "$cur" ] && continue
        set +e
        o=$(xbps-uhelper cmpver "$cur" "$item" 2>/dev/null); r2=$?
        set -e
        [ "$o/$r2" = "$GT" ] && printf '%s\n' "$item"
    done
}

# === Helper: versi HIGHER dari current, ada di release ===
find_higher_in_release(){
    local pkg="$1" cur="$2" GT
    GT=$(_cmpver_calibrate) || return 1

    local -a check_tags=()
    if [ -f "$TPL/$pkg/template" ]; then
        mapfile -t check_tags < <(tpl_supported "$pkg")
    else
        check_tags=("${ALL[@]}")
    fi

    local -A seen=()
    local tag fn ver_rev arch o r
    for tag in "${check_tags[@]}"; do
        gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1 || continue
        while IFS= read -r fn; do
            if [[ "$fn" =~ ^${pkg}-(.+_([0-9]+))\.([^.]+)\.xbps$ ]]; then
                ver_rev="${BASH_REMATCH[1]}"
                arch="${BASH_REMATCH[3]}"
                set +e
                o=$(xbps-uhelper cmpver "$ver_rev" "$cur" 2>/dev/null); r=$?
                set -e
                if [ "$o/$r" = "$GT" ]; then
                    seen["$ver_rev"]="${seen[$ver_rev]:-} $arch"
                fi
            fi
        done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
    done

    local v
    for v in "${!seen[@]}"; do
        printf '%s %s\n' "$v" "${seen[$v]}"
    done | sort -r
}

# === Menu: pilih target rollback (< current) ===
menu_rollback_target(){
    local pkg="$1"
    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    local GT
    GT=$(_cmpver_calibrate) || { err "cmpver tidak tersedia"; return 1; }

    local -a valid=()
    mapfile -t valid < <(_gather_lower_versions "$pkg" "$cur" "$GT")

    if [ ${#valid[@]} -eq 0 ]; then
        warn "Tidak ada versi < $cur untuk $pkg" >&2
        local -a higher_vers=()
        while IFS=' ' read -r ver _; do
            [ -n "$ver" ] && higher_vers+=("$ver")
        done < <(find_higher_in_release "$pkg" "$cur" 2>/dev/null || true)

        if [ ${#higher_vers[@]} -gt 0 ]; then
            echo "" >&2
            info "Namun ada versi LEBIH TINGGI di release:" >&2
            local v
            for v in "${higher_vers[@]}"; do info "  - $v" >&2; done
            echo "" >&2
            info "Kalau maksud Anda MENGHAPUS versi tersebut dari release (bukan rollback)," >&2
            info "gunakan: tools --yank $pkg:<ver_rev>" >&2
        fi
        return 1
    fi

    # Sort DESC
    local -a sorted=()
    local -A used=()
    local i j best n=${#valid[@]}
    for ((j=0; j<n; j++)); do
        best=-1
        for ((i=0; i<n; i++)); do
            [ -n "${used[$i]:-}" ] && continue
            if [ "$best" -lt 0 ]; then best=$i; continue; fi
            set +e
            local o3 r3
            o3=$(xbps-uhelper cmpver "${valid[$i]}" "${valid[$best]}" 2>/dev/null); r3=$?
            set -e
            [ "$o3/$r3" = "$GT" ] && best=$i
        done
        used[$best]=1
        sorted+=("${valid[$best]}")
    done
    valid=("${sorted[@]}")

    echo "" >&2
    info "Rollback — $pkg" >&2
    echo "    Current: $cur" >&2
    echo "" >&2
    info "Pilih target (hanya < $cur):" >&2
    local i2=1
    for v in "${valid[@]}"; do
        printf '    [%d] %s\n' "$i2" "$v" >&2
        i2=$((i2+1))
    done
    printf '    [%d] ketik manual\n' "$i2" >&2
    echo "" >&2

    local ans=""
    read -rp "[?] Pilih [default: 1] / q: " ans || ans=""
    case "$ans" in
        q|Q) return 1 ;;
        "") printf '%s\n' "${valid[0]}"; return 0 ;;
    esac
    if [[ "$ans" =~ ^[0-9]+$ ]]; then
        if [ "$ans" -ge 1 ] && [ "$ans" -le ${#valid[@]} ]; then
            printf '%s\n' "${valid[$((ans-1))]}"; return 0
        elif [ "$ans" -eq "$i2" ]; then
            read -rp "Versi manual: " ans || ans=""
            [ -n "$ans" ] || return 1
            printf '%s\n' "$ans"; return 0
        fi
        warn "Nomor di luar rentang" >&2; return 1
    fi
    printf '%s\n' "$ans"
}

# === Menu: pilih arch (dipakai rollback & yank) ===
menu_rollback_arch(){
    local pkg="$1" target="$2"
    local sup=() a i
    mapfile -t sup < <(tpl_supported "$pkg")
    [ ${#sup[@]} -gt 0 ] || die "$pkg: tidak ada arsitektur"

    if tpl_is_noarch "$pkg"; then
        printf '%s\n' "${sup[@]}"
        return 0
    fi

    echo "" >&2
    info "Architecture — $pkg ($target)" >&2
    i=1
    for a in "${ALL[@]}"; do
        if in_list "${sup[*]}" "$a"; then
            printf '    [%d] %s\n' "$i" "$a" >&2
        fi
        i=$((i+1))
    done
    printf '    [%d] all (semua arch)\n' "$i" >&2
    echo "" >&2

    local ch=""
    read -rp "[?] Choose (pisah spasi) [default: all]: " ch || ch=""
    ch="${ch:-all}"

    local out="" num idx matched
    for num in $ch; do
        if [ "$num" = "all" ]; then
            printf '%s\n' "${sup[@]}"; return 0
        fi
        if [[ "$num" =~ ^[0-9]+$ ]]; then
            idx=1
            matched=0
            for a in "${sup[@]}"; do
                if [ "$idx" = "$num" ]; then
                    in_list "$out" "$a" || out="$out $a"
                    matched=1; break
                fi
                idx=$((idx+1))
            done
            [ "$matched" = 1 ] || warn "nomor $num di luar rentang" >&2
        elif in_list "${sup[*]}" "$num"; then
            in_list "$out" "$num" || out="$out $num"
        else
            warn "pilihan '$num' diabaikan" >&2
        fi
    done

    [ -n "$out" ] || die "tidak ada arsitektur valid dipilih"
    printf '%s\n' $out
}

# === Helper: konfirmasi + trigger yank ===
_yank_trigger(){
    local spec="$1" yes="${2:-0}"
    [ -n "$spec" ] || die "_yank_trigger: spec kosong"

    if ! [[ "$spec" =~ ^[A-Za-z0-9._+-]+:[A-Za-z0-9._+@-]+(,[A-Za-z0-9._+-]+:[A-Za-z0-9._+@-]+)*$ ]]; then
        die "yank spec tidak valid: $spec
     Format: pkg:ver_rev[@arch] (dipisah koma)"
    fi

    if [ "$yes" != 1 ]; then
        info "Akan yank: $spec"
        local ans=""
        read -rp "Lanjut? [y/N] " ans || ans=""
        [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
    fi

    # Hitung tags dari paket yang di-yank
    local tags_used="" e pkg arch a
    IFS=',' read -ra entries <<< "$spec"
    for e in "${entries[@]}"; do
        pkg="${e%%:*}"
        local rest="${e#*:}"
        arch=""
        if [[ "$rest" == *"@"* ]]; then arch="${rest#*@}"; fi
        if [ -n "$arch" ] && [ "$arch" != "all" ]; then
            in_list "$tags_used" "$arch" || tags_used="$tags_used $arch"
        else
            if [ -f "$TPL/$pkg/template" ]; then
                for a in $(tpl_supported "$pkg"); do
                    in_list "$tags_used" "$a" || tags_used="$tags_used $a"
                done
            else
                for a in "${ALL[@]}"; do
                    in_list "$tags_used" "$a" || tags_used="$tags_used $a"
                done
            fi
        fi
    done
    tags_used=$(echo $tags_used | xargs)

    info "Trigger CI: tags=\"$tags_used\" yank=\"$spec\""
    if gh workflow run process.yml -R "$GH_REPO" -f tags="$tags_used" -f yank="$spec"; then
        ok "CI triggered"
        info "Pantau: gh run watch -R $GH_REPO"
        return 0
    fi
    err "gagal trigger CI. Manual:"
    err "  gh workflow run process.yml -R $GH_REPO -f tags=\"$tags_used\" -f yank=\"$spec\""
    return 1
}

# === cmd_yank: hapus versi spesifik dari release (tanpa ubah template) ===
cmd_yank(){
    need gh
    local spec="" yes=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -y|--yes) yes=1; shift ;;
            -*) die "yank: opsi tidak dikenal: $1" ;;
            *)
                if [ -z "$spec" ]; then spec="$1"; shift
                else die "yank: hanya satu argumen spec"
                fi ;;
        esac
    done

    # Interactive jika tanpa spec
    if [ -z "$spec" ]; then
        local pkgs=()
        mapfile -t pkgs < <(menu_pkg)
        [ ${#pkgs[@]} -eq 1 ] || die "yank: pilih TEPAT satu paket"
        local pkg="${pkgs[0]}"

        local cur_v="" cur_r="" cur=""
        if [ -f "$TPL/$pkg/template" ]; then
            cur_v=$(tpl_field "$TPL/$pkg/template" version)
            cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
            cur="${cur_v}_${cur_r}"
        fi

        info "Yank — $pkg"
        [ -n "$cur" ] && info "Template current: $cur"

        # Kumpulkan versi dari release (bukan current)
        local -a cands=()
        local -A cand_arch=()
        local tag fn ver_rev arch
        local -a check_tags=()
        if [ -f "$TPL/$pkg/template" ]; then
            mapfile -t check_tags < <(tpl_supported "$pkg")
        else
            check_tags=("${ALL[@]}")
        fi
        for tag in "${check_tags[@]}"; do
            gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1 || continue
            while IFS= read -r fn; do
                if [[ "$fn" =~ ^${pkg}-(.+_([0-9]+))\.([^.]+)\.xbps$ ]]; then
                    ver_rev="${BASH_REMATCH[1]}"
                    arch="${BASH_REMATCH[3]}"
                    [ "$ver_rev" = "$cur" ] && continue
                    if [ -z "${cand_arch[$ver_rev]:-}" ]; then
                        cands+=("$ver_rev")
                        cand_arch["$ver_rev"]="$arch"
                    else
                        in_list "${cand_arch[$ver_rev]}" "$arch" || \
                            cand_arch["$ver_rev"]="${cand_arch[$ver_rev]} $arch"
                    fi
                fi
            done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
        done

        [ ${#cands[@]} -gt 0 ] || die "tidak ada versi (selain current) di release untuk $pkg"
        echo "" >&2
        info "Versi di release:" >&2
        local i=1
        for ver_rev in "${cands[@]}"; do
            printf '    [%d] %s\n' "$i" "$ver_rev" >&2
            i=$((i+1))
        done
        echo "" >&2

        local ans=""
        read -rp "[?] Pilih versi (pisah spasi) / all / q: " ans || ans=""
        case "$ans" in
            q|Q) die "dibatalkan" ;;
            "") die "tidak ada dipilih" ;;
        esac

        local -a selected=()
        if [ "$ans" = "all" ] || [ "$ans" = "ALL" ]; then
            selected=("${cands[@]}")
        else
            local num
            for num in $ans; do
                if [[ "$num" =~ ^[0-9]+$ ]] && [ "$num" -ge 1 ] && [ "$num" -le ${#cands[@]} ]; then
                    in_list "${selected[*]}" "${cands[$((num-1))]}" || \
                        selected+=("${cands[$((num-1))]}")
                else
                    warn "nomor $num di luar rentang" >&2
                fi
            done
        fi
        [ ${#selected[@]} -gt 0 ] || die "tidak ada pilihan valid"

        # Arch menu: hanya jika 1 versi. Multi-versi → semua arch.
        if [ ${#selected[@]} -eq 1 ]; then
            local sel_ver="${selected[0]}"
            local arch_sel=() all_sup=()
            mapfile -t all_sup < <(tpl_supported "$pkg")
            mapfile -t arch_sel < <(menu_rollback_arch "$pkg" "$sel_ver")

            if [ ${#arch_sel[@]} -eq ${#all_sup[@]} ]; then
                # Semua arch → bare spec (semua tag)
                spec="$pkg:$sel_ver"
            else
                # Sebagian arch → @arch per arch
                local a2
                for a2 in "${arch_sel[@]}"; do
                    if [ -n "$spec" ]; then
                        spec="$spec,$pkg:$sel_ver@$a2"
                    else
                        spec="$pkg:$sel_ver@$a2"
                    fi
                done
            fi
        else
            # Multi-versi → semua arch untuk tiap versi
            local v
            for v in "${selected[@]}"; do
                if [ -n "$spec" ]; then
                    spec="$spec,$pkg:$v"
                else
                    spec="$pkg:$v"
                fi
            done
        fi
    fi

    _yank_trigger "$spec" "$yes"
}

# === cmd_rollback: rollback + fallback yank jika stuck ===
cmd_rollback(){
    local pkg="" target="" yes=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -y|--yes) yes=1; shift ;;
            -*) die "rollback: opsi tidak dikenal: $1" ;;
            *)
                if [ -z "$pkg" ]; then pkg="$1"
                elif [ -z "$target" ]; then target="$1"
                else die "rollback: argumen terlalu banyak"
                fi
                shift ;;
        esac
    done

    need gh
    ensure_env

    if [ -z "$pkg" ]; then
        mapfile -t pkg_arr < <(menu_pkg)
        [ ${#pkg_arr[@]} -eq 1 ] || die "rollback: pilih TEPAT satu paket"
        pkg="${pkg_arr[0]}"
    fi
    pkg_safe "$pkg" || die "nama paket tidak aman: '$pkg'"
    [ -f "$TPL/$pkg/template" ] || die "template tidak ada: $TPL/$pkg/template"

    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    if [ -z "$target" ]; then
        if ! target=$(menu_rollback_target "$pkg"); then
            die "dibatalkan"
        fi
    fi
    local tgt_v tgt_r
    if [[ "$target" =~ ^(.+)_([0-9]+)$ ]]; then
        tgt_v="${BASH_REMATCH[1]}"; tgt_r="${BASH_REMATCH[2]}"
    else
        tgt_v="$target"; tgt_r="1"
    fi
    target="${tgt_v}_${tgt_r}"

    # State: target == current → mungkin butuh YANK
    if [ "$target" = "$cur" ]; then
        warn "target == current ($cur)"
        local -a higher=()
        while IFS=' ' read -r ver _; do
            [ -n "$ver" ] && higher+=("$ver")
        done < <(find_higher_in_release "$pkg" "$cur" 2>/dev/null || true)

        if [ ${#higher[@]} -gt 0 ]; then
            echo "" >&2
            info "Ada versi LEBIH TINGGI di release (kemungkinan butuh yank):" >&2
            local v
            for v in "${higher[@]}"; do info "  - $v" >&2; done
            echo "" >&2
            info "Kalau maksud Anda MENGHAPUS versi tersebut dari release, jalankan:" >&2
            info "  tools --yank $pkg:${higher[*]}" >&2
            echo "" >&2
            if [ "$yes" != 1 ]; then
                local ans=""
                read -rp "Yank versi tersebut sekarang? [y/N] " ans || ans=""
                if [[ ${ans,,} == y* ]]; then
                    local spec=""
                    for v in "${higher[@]}"; do
                        if [ -n "$spec" ]; then spec="$spec,$pkg:$v"
                        else spec="$pkg:$v"
                        fi
                    done
                    return $(_yank_trigger "$spec" 1; echo $?)
                fi
            fi
        fi
        die "tidak ada yang dilakukan"
    fi

    local GT
    GT=$(_cmpver_calibrate) || die "cmpver tidak tersedia"
    set +e
    local cmp_o cmp_r
    cmp_o=$(xbps-uhelper cmpver "$cur" "$target" 2>/dev/null); cmp_r=$?
    set -e
    if [ "$cmp_o/$cmp_r" != "$GT" ]; then
        die "target ($target) >= current ($cur). Rollback harus ke versi LEBIH RENDAH."
    fi

    local sel_archs=() all_sup=()
    mapfile -t all_sup < <(tpl_supported "$pkg")
    [ ${#all_sup[@]} -gt 0 ] || die "$pkg: tidak ada arch"

    if tpl_is_noarch "$pkg"; then
        sel_archs=("${all_sup[@]}")
        info "noarch: rollback semua ${#all_sup[@]} tag"
    elif [ "$yes" = 1 ]; then
        sel_archs=("${all_sup[@]}")
        info "Mode --yes: rollback semua ${#all_sup[@]} arch"
    else
        mapfile -t sel_archs < <(menu_rollback_arch "$pkg" "$target")
    fi
    [ ${#sel_archs[@]} -gt 0 ] || die "tidak ada arch dipilih"

    echo "" >&2
    info "Plan rollback:" >&2
    echo "    Package     : $pkg" >&2
    echo "    Current     : $cur" >&2
    echo "    Target      : $target" >&2
    echo "    Rollback on : ${sel_archs[*]}" >&2
    if [ ${#sel_archs[@]} -lt ${#all_sup[@]} ]; then
        local not_r="" a2
        for a2 in "${all_sup[@]}"; do
            in_list "${sel_archs[*]}" "$a2" || not_r="$not_r $a2"
        done
        echo "    Not touched :${not_r}" >&2
    fi
    echo "" >&2

    if [ "$yes" != 1 ]; then
        warn "User dengan $cur terinstall TIDAK auto-downgrade."
        local ans=""
        read -rp "Lanjut rollback $pkg: $cur → $target? [y/N] " ans || ans=""
        [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
    fi

    local bak_v="$cur_v" bak_r="$cur_r"
    info "STEP 1/4: build target ($target)..."
    sed -i "s/^version=.*/version=${tgt_v}/" "$TPL/$pkg/template"
    sed -i "s/^revision=.*/revision=${tgt_r}/" "$TPL/$pkg/template"

    local rc=0
    _build_impl force "$pkg" -a "${sel_archs[*]}" || rc=$?
    if [ "$rc" != 0 ]; then
        warn "build gagal — restore template ke ${bak_v}_${bak_r}"
        sed -i "s/^version=.*/version=${bak_v}/" "$TPL/$pkg/template"
        sed -i "s/^revision=.*/revision=${bak_r}/" "$TPL/$pkg/template"
        die "rollback dibatalkan: build gagal, release tidak disentuh"
    fi
    ok "build target $target berhasil"

    info "STEP 2/4: upload $target..."
    if ! T4N_SKIP_CI_TRIGGER=1 T4N_ROLLBACK_ARCHS="${sel_archs[*]}" cmd_upload "$pkg"; then
        warn "upload gagal — rollback parsial (template = target)"
        die "upload gagal; periksa GH auth lalu tools -u $pkg"
    fi
    ok "upload $target selesai"

    info "STEP 3/4: trigger CI yank=$cur..."
    local yank_str="" tag
    for tag in "${sel_archs[@]}"; do
        if [ -n "$yank_str" ]; then yank_str="$yank_str,$pkg:$cur@$tag"
        else yank_str="$pkg:$cur@$tag"
        fi
    done
    _yank_trigger "$yank_str" 1 || return 1

    echo "" >&2
    ok "Rollback $pkg: $cur → $target (${#sel_archs[@]} arch)" >&2
    info "Setelah CI selesai, user baru dapat $target" >&2
    return 0
}