# Rollback: kembali ke version_revision stabil sebelumnya.
# Alur: filter versi < current → pilih target → pilih arch → build → upload → yank via CI.

# Menu: pilih target versi rollback (hanya < current). Stdout: "ver_rev".
menu_rollback_target(){
    local pkg="$1"
    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    if ! command -v xbps-uhelper >/dev/null 2>&1; then
        err "xbps-uhelper tidak ada — tidak bisa filter versi" >&2
        return 1
    fi

    # Kalibrasi cmpver
    set +e
    local gt_out gt_rc lt_out lt_rc
    gt_out=$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null); gt_rc=$?
    lt_out=$(xbps-uhelper cmpver 1.0_1 2.0_1 2>/dev/null); lt_rc=$?
    set -e
    if [ "$gt_out/$gt_rc" = "$lt_out/$lt_rc" ]; then
        err "cmpver ambigu — tidak bisa filter versi" >&2
        return 1
    fi

    # Kumpulkan kandidat dari git log + release
    local -a raw=()
    local tpl_rel="pkg-template/$pkg/template"
    local commit content v r item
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
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        local fn vv
        if gh release view "$HOST_ARCH" -R "$GH_REPO" >/dev/null 2>&1; then
            while IFS= read -r fn; do
                if [[ "$fn" =~ ^${pkg}-(.+_([0-9]+))\.([^.]+)\.xbps$ ]]; then
                    vv="${BASH_REMATCH[1]}"
                    in_list "${raw[*]}" "$vv" || raw+=("$vv")
                fi
            done < <(gh release view "$HOST_ARCH" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
        fi
    fi

    # Filter: hanya versi < current
    local -a valid=()
    for item in "${raw[@]}"; do
        [ "$item" = "$cur" ] && continue
        set +e
        local o r2
        o=$(xbps-uhelper cmpver "$cur" "$item" 2>/dev/null); r2=$?
        set -e
        [ "$o/$r2" = "$gt_out/$gt_rc" ] && valid+=("$item")
    done

    if [ ${#valid[@]} -eq 0 ]; then
        err "Tidak ada versi < $cur untuk $pkg" >&2
        info "Sumber: git log + release $HOST_ARCH" >&2
        info "Pakai manual: tools -r $pkg <version>" >&2
        return 1
    fi

    # Sort DESC (tertinggi = terdekat dari current dulu)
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
            [ "$o3/$r3" = "$gt_out/$gt_rc" ] && best=$i
        done
        used[$best]=1
        sorted+=("${valid[$best]}")
    done
    valid=("${sorted[@]}")

    # Menu
    echo "" >&2
    info "Rollback — $pkg" >&2
    echo "    Current: $cur" >&2
    echo "" >&2
    info "Pilih target (hanya < $cur):" >&2
    local i2=1
    for item in "${valid[@]}"; do
        printf '    [%d] %s\n' "$i2" "$item" >&2
        i2=$((i2+1))
    done
    printf '    [%d] ketik manual (mis: 1.0.0_5 atau 1.0.0)\n' "$i2" >&2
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

# Menu: pilih arch rollback. noarch → semua.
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
    info "Architecture rollback — $pkg → $target" >&2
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
    read -rp "[?] Choose (pisah spasi, contoh: 1 3 6) [default: all]: " ch || ch=""
    ch="${ch:-all}"

    local out="" num idx
    for num in $ch; do
        if [ "$num" = "all" ]; then
            printf '%s\n' "${sup[@]}"; return 0
        fi
        if [[ "$num" =~ ^[0-9]+$ ]]; then
            idx=1
            local matched=0
            for a in "${sup[@]}"; do
                if [ "$idx" = "$num" ]; then
                    in_list "$out" "$a" || out="$out $a"
                    matched=1
                    break
                fi
                idx=$((idx+1))
            done
            [ "$matched" = 1 ] || warn "nomor $num di luar rentang 1..${#sup[@]}" >&2
        elif in_list "${sup[*]}" "$num"; then
            in_list "$out" "$num" || out="$out $num"
        else
            warn "pilihan '$num' diabaikan" >&2
        fi
    done

    [ -n "$out" ] || die "tidak ada arsitektur valid dipilih"
    printf '%s\n' $out
}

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

    # 1. Package
    if [ -z "$pkg" ]; then
        mapfile -t pkg_arr < <(menu_pkg)
        [ ${#pkg_arr[@]} -eq 1 ] || die "rollback: pilih TEPAT satu paket"
        pkg="${pkg_arr[0]}"
    fi
    pkg_safe "$pkg" || die "nama paket tidak aman: '$pkg'"
    [ -f "$TPL/$pkg/template" ] || die "template tidak ada: $TPL/$pkg/template"

    # 2. Current
    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    # 3. Target
    if [ -z "$target" ]; then
        target=$(menu_rollback_target "$pkg") || die "dibatalkan"
    fi
    local tgt_v tgt_r
    if [[ "$target" =~ ^(.+)_([0-9]+)$ ]]; then
        tgt_v="${BASH_REMATCH[1]}"; tgt_r="${BASH_REMATCH[2]}"
    else
        tgt_v="$target"; tgt_r="1"
    fi
    target="${tgt_v}_${tgt_r}"
    [ "$target" = "$cur" ] && die "target == current ($target)"

    # 4. Validate target < current
    if command -v xbps-uhelper >/dev/null 2>&1; then
        set +e
        local gt_o gt_r cmp_o cmp_r
        gt_o=$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null); gt_r=$?
        cmp_o=$(xbps-uhelper cmpver "$cur" "$target" 2>/dev/null); cmp_r=$?
        set -e
        if [ "$cmp_o/$cmp_r" != "$gt_o/$gt_r" ]; then
            die "target ($target) >= current ($cur). Rollback harus ke versi LEBIH RENDAH."
        fi
    fi

    # 5. Arch
    local sel_archs=() all_sup=()
    mapfile -t all_sup < <(tpl_supported "$pkg")
    [ ${#all_sup[@]} -gt 0 ] || die "$pkg: tidak ada arch support"

    if tpl_is_noarch "$pkg"; then
        sel_archs=("${all_sup[@]}")
        info "noarch: rollback semua ${#all_sup[@]} tag (file sama)"
    elif [ "$yes" = 1 ]; then
        sel_archs=("${all_sup[@]}")
        info "Mode --yes: rollback semua ${#all_sup[@]} arch"
    else
        mapfile -t sel_archs < <(menu_rollback_arch "$pkg" "$target")
    fi
    [ ${#sel_archs[@]} -gt 0 ] || die "tidak ada arch dipilih"

    # 6. Plan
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

    # 7. Update template + build
    local bak_v="$cur_v" bak_r="$cur_r"
    info "STEP 1/4: build target ($target)..."
    sed -i "s/^version=.*/version=${tgt_v}/" "$TPL/$pkg/template"
    sed -i "s/^revision=.*/revision=${tgt_r}/" "$TPL/$pkg/template"

    local rc=0
    _build_impl force "$pkg" -a "${sel_archs[*]}" || rc=$?
    if [ "$rc" != 0 ]; then
        warn "build gagal — restore template"
        sed -i "s/^version=.*/version=${bak_v}/" "$TPL/$pkg/template"
        sed -i "s/^revision=.*/revision=${bak_r}/" "$TPL/$pkg/template"
        die "rollback dibatalkan: build gagal, release tidak disentuh"
    fi
    ok "build target $target berhasil"

    # 8. Upload
    info "STEP 2/4: upload $target (archs: ${sel_archs[*]})..."
    if ! T4N_SKIP_CI_TRIGGER=1 T4N_ROLLBACK_ARCHS="${sel_archs[*]}" cmd_upload "$pkg"; then
        warn "upload gagal — rollback parsial (template = target)"
        die "upload gagal; periksa GH auth lalu tools -u $pkg"
    fi
    ok "upload $target selesai"

    # 9. Yank + trigger
    info "STEP 3/4: trigger CI yank=$cur..."
    local yank_str="" tag
    for tag in "${sel_archs[@]}"; do
        if [ -n "$yank_str" ]; then yank_str="$yank_str,$pkg:$cur@$tag"
        else yank_str="$pkg:$cur@$tag"
        fi
    done
    local tags_str="${sel_archs[*]}"
    if gh workflow run process.yml -R "$GH_REPO" \
        -f tags="$tags_str" -f yank="$yank_str"; then
        ok "CI triggered"
        info "Pantau: gh run watch -R $GH_REPO"
    else
        warn "trigger CI gagal. Manual:"
        warn "  gh workflow run process.yml -R $GH_REPO -f tags=\"$tags_str\" -f yank=\"$yank_str\""
        return 1
    fi

    # 10. Summary
    echo "" >&2
    ok "Rollback $pkg: $cur → $target (${#sel_archs[@]} arch)" >&2
    info "Setelah CI selesai, user baru dapat $target" >&2
    return 0
}