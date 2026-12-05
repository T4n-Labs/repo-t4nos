# Rollback + Yank: operasi turun versi / hapus versi dari release.
# Catatan: _gt, _parse_xbps_fn, _release_versions, _published_current,
# _local_versions, dan _grid_show sudah ada di common.sh.

# === Helper: versi dari riwayat git template ===
_git_versions(){
    local pkg="$1" rel="pkg-template/$pkg/template" c content v r
    git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1 || return 0
    while IFS= read -r c; do
        content=$(git -C "$REPO_DIR" show "${c}:${rel}" 2>/dev/null) || continue
        v=$(printf '%s\n' "$content" | sed -n 's/^version=//p' | head -1)
        r=$(printf '%s\n' "$content" | sed -n 's/^revision=//p' | head -1)
        [ -n "$v" ] && printf '%s\n' "${v}_${r:-1}"
    done < <(git -C "$REPO_DIR" log --format=%H -n 30 -- "$rel" 2>/dev/null)
}

# === Helper: union semua versi, urut ASC (lama -> baru) ===
_all_versions(){
    local pkg="$1" item tv tr
    tv=$(tpl_field "$TPL/$pkg/template" version)
    tr=$(tpl_field "$TPL/$pkg/template" revision)
    local -a raw=()
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        in_list "${raw[*]}" "$item" || raw+=("$item")
    done < <({
        _release_versions "$pkg" | cut -d' ' -f1
        _local_versions "$pkg"
        _git_versions "$pkg"
        printf '%s\n' "${tv}_${tr:-1}"
    } 2>/dev/null)
    local -a sorted=() tmp=()
    local x y ins
    for x in "${raw[@]}"; do
        ins=0; tmp=()
        for y in "${sorted[@]}"; do
            if [ "$ins" = 0 ] && _gt "$y" "$x"; then tmp+=("$x"); ins=1; fi
            tmp+=("$y")
        done
        [ "$ins" = 0 ] && tmp+=("$x")
        sorted=("${tmp[@]}")
    done
    [ ${#sorted[@]} -gt 0 ] && printf '%s\n' "${sorted[@]}"
}

# === Menu versi: header current PUBLISH, pilih SATU target ===
menu_rollback_target(){
    local pkg="$1"
    local cur_pub; cur_pub=$(_published_current "$pkg")
    local -a vers=(); mapfile -t vers < <(_all_versions "$pkg")
    [ ${#vers[@]} -gt 0 ] || { warn "tidak ada versi diketahui untuk $pkg"; return 1; }
    local -a disp=()
    local v
    for v in "${vers[@]}"; do
        if [ "$v" = "$cur_pub" ]; then disp+=("$v (current)"); else disp+=("$v"); fi
    done
    _GRID=("${disp[@]}")
    local page=1 pages=$(( (${#vers[@]}+_PAGE-1)/_PAGE )) ans tok i rc
    while :; do
        _grid_show "Version(Currents : ${cur_pub:-belum ada})" "$page"
        _read_prompt "[?] Nomor (pisah spasi) / version / n p q: " ans
        rc=$?
        if [ "$rc" -eq 130 ]; then exit 130; fi
        if [ "$rc" -ne 0 ]; then die "stdin ditutup"; fi

        case "$ans" in
            q|Q) return 1 ;;
            n|N) page=$(( page % pages + 1 )); continue ;;
            p|P) page=$(( (page+pages-2) % pages + 1 )); continue ;;
        esac
        local -a sel=()
        for tok in $ans; do
            if [[ "$tok" =~ ^[0-9]+$ ]]; then
                i=$((tok-1))
                if [ "$i" -ge 0 ] && [ "$i" -lt ${#vers[@]} ]; then sel+=("${vers[$i]}")
                else warn "nomor $tok di luar rentang" >&2; fi
            else
                local mv="$tok"; [[ "$mv" =~ _[0-9]+$ ]] || mv="${mv}_1"
                sel+=("$mv")
            fi
        done
        if [ ${#sel[@]} -eq 1 ]; then printf '%s\n' "${sel[0]}"; return 0; fi
        warn "pilih TEPAT satu versi target" >&2
    done
}

# === Menu arch: grid alfabetis + all, multi-select ===
menu_rollback_arch(){
    local pkg="$1" target="$2"
    local -a sup=(); mapfile -t sup < <(tpl_supported "$pkg")
    [ ${#sup[@]} -gt 0 ] || die "$pkg: tidak ada arsitektur"
    if tpl_is_noarch "$pkg"; then printf '%s\n' "${sup[@]}"; return 0; fi
    mapfile -t sup < <(printf '%s\n' "${sup[@]}" | sort)
    local -a disp=("${sup[@]}" "all")
    _GRID=("${disp[@]}")
    local page=1 pages=$(( (${#disp[@]}+_PAGE-1)/_PAGE )) ans tok i out="" rc
    while :; do
        _grid_show "Archs" "$page"
        _read_prompt "[?] Nomor (pisah spasi) / archs / n p q: " ans
        rc=$?
        if [ "$rc" -eq 130 ]; then exit 130; fi
        if [ "$rc" -ne 0 ]; then die "stdin ditutup"; fi

        case "$ans" in
            q|Q) die "dibatalkan" ;;
            n|N) page=$(( page % pages + 1 )); continue ;;
            p|P) page=$(( (page+pages-2) % pages + 1 )); continue ;;
        esac
        out=""
        for tok in $ans; do
            local pick=""
            if [[ "$tok" =~ ^[0-9]+$ ]]; then
                i=$((tok-1))
                [ "$i" -ge 0 ] && [ "$i" -lt ${#disp[@]} ] && pick="${disp[$i]}"
            elif [ "$tok" = all ] || in_list "${sup[*]}" "$tok"; then
                pick="$tok"
            fi
            [ -n "$pick" ] || { warn "pilihan '$tok' diabaikan" >&2; continue; }
            if [ "$pick" = all ]; then printf '%s\n' "${sup[@]}"; return 0; fi
            in_list "$out" "$pick" || out="$out $pick"
        done
        if [ -n "$out" ]; then printf '%s\n' $out; return 0; fi
        warn "tidak ada arch valid dipilih" >&2
    done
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
        local ans="" rc
        _read_prompt "Lanjut? [y/N] " ans
        rc=$?
        if [ "$rc" -eq 130 ]; then exit 130; fi
        [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
    fi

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
        _watch_ci_prompt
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
        [ -n "$cur" ] && info "  Template current: $cur"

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
                if _parse_xbps_fn "$pkg" "$fn"; then
                    ver_rev="$_VER_REV"
                    arch="$_ARCH"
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

        local ans="" rc
        _read_prompt "[?] Pilih versi (pisah spasi) / all / q: " ans
        rc=$?
        if [ "$rc" -eq 130 ]; then exit 130; fi
        if [ "$rc" -ne 0 ]; then die "tidak ada dipilih"; fi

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

        if [ ${#selected[@]} -eq 1 ]; then
            local sel_ver="${selected[0]}"
            local arch_sel=() all_sup=()
            mapfile -t all_sup < <(tpl_supported "$pkg")
            mapfile -t arch_sel < <(menu_rollback_arch "$pkg" "$sel_ver")

            if [ ${#arch_sel[@]} -eq ${#all_sup[@]} ]; then
                spec="$pkg:$sel_ver"
            else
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

# === cmd_rollback: interaktif 3 menu + auto-yank / republish ===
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
        local -a pa=(); mapfile -t pa < <(menu_pkg)
        [ ${#pa[@]} -eq 1 ] || die "rollback: pilih TEPAT satu paket"
        pkg="${pa[0]}"
    fi
    pkg_safe "$pkg" || die "nama paket tidak aman: '$pkg'"
    [ -f "$TPL/$pkg/template" ] || die "template tidak ada: $TPL/$pkg/template"

    local cur_pub tpl_v tpl_r tpl_cur
    cur_pub=$(_published_current "$pkg")
    tpl_v=$(tpl_field "$TPL/$pkg/template" version)
    tpl_r=$(tpl_field "$TPL/$pkg/template" revision); tpl_r="${tpl_r:-1}"
    tpl_cur="${tpl_v}_${tpl_r}"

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

    # mode: republish (== current publish) / publish (belum ada) / rollback (< current)
    local mode="rollback"
    if [ -z "$cur_pub" ]; then
        mode="publish"
    elif [ "$target" = "$cur_pub" ]; then
        mode="republish"
    elif _gt "$target" "$cur_pub"; then
        die "target ($target) > current publish ($cur_pub). Itu UPGRADE, bukan rollback (pakai -b lalu -u)."
    fi

    local -a sel=() all_sup=()
    mapfile -t all_sup < <(tpl_supported "$pkg")
    [ ${#all_sup[@]} -gt 0 ] || die "$pkg: tidak ada arch"
    if tpl_is_noarch "$pkg" || [ "$yes" = 1 ]; then
        sel=("${all_sup[@]}")
    else
        mapfile -t sel < <(menu_rollback_arch "$pkg" "$target")
    fi
    [ ${#sel[@]} -gt 0 ] || die "tidak ada arch dipilih"

    # daftar yank = versi release > target
    local -a yank_vers=()
    local yv ya
    while IFS=' ' read -r yv ya; do
        [ -n "$yv" ] || continue
        if _gt "$yv" "$target"; then
            in_list "${yank_vers[*]}" "$yv" || yank_vers+=("$yv")
        fi
    done < <(_release_versions "$pkg")

    echo "" >&2
    info "Plan rollback:" >&2
    echo "    Package        : $pkg" >&2
    echo "    Current publish: ${cur_pub:-belum ada}" >&2
    echo "    Template       : $tpl_cur" >&2
    echo "    Target         : $target" >&2
    echo "    Mode           : $mode" >&2
    echo "    Archs          : ${sel[*]}" >&2
    if [ ${#yank_vers[@]} -gt 0 ]; then
        echo "    Yank (auto)    : ${yank_vers[*]}" >&2
    fi
    echo "" >&2
    if [ "$yes" != 1 ]; then
        warn "User dengan versi terinstall TIDAK auto-downgrade."
        local ans="" rc
        _read_prompt "Lanjut? [y/N] " ans
        rc=$?
        if [ "$rc" -eq 130 ]; then exit 130; fi
        [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
    fi

    # STEP 1: pastikan biner target ada; build yang kurang
    local -a missing=()
    local a fn
    if tpl_is_noarch "$pkg"; then
        [ -f "$VP/hostdir/binpkgs/${pkg}-${target}.noarch.xbps" ] || missing=("noarch")
    else
        for a in "${sel[@]}"; do
            fn="$VP/hostdir/binpkgs/${pkg}-${target}.${a}.xbps"
            [ -f "$fn" ] || missing+=("$a")
        done
    fi
    local bak_v="$tpl_v" bak_r="$tpl_r"
    if [ "$tpl_cur" != "$target" ]; then
        sed -i "s/^version=.*/version=${tgt_v}/" "$TPL/$pkg/template"
        sed -i "s/^revision=.*/revision=${tgt_r}/" "$TPL/$pkg/template"
    fi

    if [ ${#missing[@]} -gt 0 ]; then
        info "STEP 1/3: build $target (arch kurang: ${missing[*]})..."
        if ! _build_impl force "$pkg" -a "${sel[*]}"; then
            sed -i "s/^version=.*/version=${bak_v}/" "$TPL/$pkg/template"
            sed -i "s/^revision=.*/revision=${bak_r}/" "$TPL/$pkg/template"
            die "build gagal; template dipulihkan, release tidak disentuh"
        fi
    else
        info "STEP 1/3: biner $target sudah ada (${#sel[@]} arch) — skip build"
    fi

    # STEP 2: upload target, CI ditahan
    info "STEP 2/3: upload $target (CI ditahan)..."
    if ! T4N_SKIP_CI_TRIGGER=1 T4N_ROLLBACK_ARCHS="${sel[*]}" T4N_UPLOAD_VERSION="$target" cmd_upload "$pkg"; then
        warn "upload gagal — rollback parsial (template = target)"
        die "upload gagal; periksa GH auth lalu tools -u $pkg"
    fi
    ok "upload $target selesai"

    # STEP 3: trigger CI yank current
    if [ -n "$cur_pub" ] && [ "$cur_pub" != "$target" ]; then
        info "STEP 3/3: trigger CI yank=$cur_pub..."
        local yank_str="" tag
        for tag in "${sel[@]}"; do
            if [ -n "$yank_str" ]; then yank_str="$yank_str,$pkg:$cur_pub@$tag"
            else yank_str="$pkg:$cur_pub@$tag"
            fi
        done
        _yank_trigger "$yank_str" 1 || return 1
    else
        info "STEP 3/3: trigger CI index (tanpa yank)..."
        if gh workflow run process.yml -R "$GH_REPO" -f tags="${sel[*]}" -f yank=""; then
            ok "CI triggered"
            _watch_ci_prompt
        else
            die "gagal trigger CI"
        fi
    fi

    echo "" >&2
    ok "Rollback $pkg: $cur_pub → $target (${#sel[@]} arch)" >&2
    info "Setelah CI selesai, user baru dapat $target" >&2
    return 0
}