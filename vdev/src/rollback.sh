# Rollback: kembali ke version_revision sebelumnya yang stabil.
# Alur:
#   1. Baca current dari template
#   2. Tentukan target (arg atau interaktif dari git/release)
#   3. Validasi target < current (cmpver)
#   4. Konfirmasi
#   5. Update template → target, build (failsafe)
#   6. Upload target (kedua versi coexist sementara)
#   7. Trigger CI dengan YANK=current → CI pilih target, prune current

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

    pkg_safe "$pkg" || die "nama paket tidak aman: '$pkg'"
    [ -f "$TPL/$pkg/template" ] || die "template tidak ada: $TPL/$pkg/template"
    need gh

    # 1. Current
    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    # 2. Target
    if [ -z "$target" ]; then
        target=$(pick_rollback_target "$pkg") || die "tidak ada target dipilih"
    fi
    local tgt_v tgt_r
    if [[ "$target" =~ ^(.+)_([0-9]+)$ ]]; then
        tgt_v="${BASH_REMATCH[1]}"; tgt_r="${BASH_REMATCH[2]}"
    else
        tgt_v="$target"; tgt_r="1"
    fi
    target="${tgt_v}_${tgt_r}"

    [ "$target" = "$cur" ] && die "target == current ($target) — tidak ada yang berubah"

    # 3. Validate target < current
    if command -v xbps-uhelper >/dev/null 2>&1; then
        set +e
        local gt_out gt_rc cmp_out cmp_rc
        gt_out=$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null); gt_rc=$?
        cmp_out=$(xbps-uhelper cmpver "$cur" "$target" 2>/dev/null); cmp_rc=$?
        set -e
        if [ "$cmp_out/$cmp_rc" != "$gt_out/$gt_rc" ]; then
            die "target ($target) >= current ($cur). Rollback harus ke versi LEBIH RENDAH."
        fi
    fi

    # 4. Archs + plan
    local sup=() noarch=0
    mapfile -t sup < <(tpl_supported "$pkg")
    [ ${#sup[@]} -gt 0 ] || die "$pkg: tidak ada arch support"
    tpl_is_noarch "$pkg" && noarch=1

    echo "" >&2
    info "Rollback: $pkg"
    info "  Current     : $cur"
    info "  Target      : $target"
    info "  Archs       : ${#sup[@]} (${sup[*]})"
    info "  Mode        : $([ "$noarch" = 1 ] && echo 'noarch (1 file per tag)' || echo "per-arch (${#sup[@]} file per tag)")"
    info "  Aksi        : build target → upload → trigger CI dengan YANK=$pkg:$cur"
    info "                CI akan: skip $cur, pick $target, prune $cur, regen index"
    echo "" >&2

    if [ "$yes" != 1 ]; then
        warn "Rollback: user baru akan dapat $target. User dengan $cur terinstall TIDAK auto-downgrade."
        local ans=""
        read -rp "Lanjut rollback $pkg: $cur → $target? [y/N] " ans || ans=""
        [[ ${ans,,} == y* ]] || { info "dibatalkan"; return 1; }
    fi

    # 5. Backup + update template + build (failsafe)
    local bak_v="$cur_v" bak_r="$cur_r"
    info "STEP 1/4: build target ($target)..."
    sed -i "s/^version=.*/version=${tgt_v}/" "$TPL/$pkg/template"
    sed -i "s/^revision=.*/revision=${tgt_r}/" "$TPL/$pkg/template"

    local rc=0
    _build_impl force "$pkg" -a "${sup[*]}" || rc=$?
    if [ "$rc" != 0 ]; then
        warn "build target gagal — restore template ke $bak_v"_"$bak_r"
        sed -i "s/^version=.*/version=${bak_v}/" "$TPL/$pkg/template"
        sed -i "s/^revision=.*/revision=${bak_r}/" "$TPL/$pkg/template"
        die "rollback dibatalkan: build gagal, release tidak disentuh"
    fi
    ok "build target $target berhasil untuk ${#sup[@]} arch"

    # 6. Upload target (tanpa trigger CI)
    info "STEP 2/4: upload $target ke release..."
    T4N_SKIP_CI_TRIGGER=1 cmd_upload "$pkg" || {
        warn "upload gagal — template tetap di target (rollback parsial)"
        die "upload gagal; periksa GH auth dan coba lagi dengan tools -u"
    }
    ok "upload $target selesai"

    # 7. Trigger CI dengan YANK
    info "STEP 3/4: trigger CI dengan YANK=$pkg:$cur..."
    local tags_str="${sup[*]}"
    if gh workflow run process.yml -R "$GH_REPO" \
        -f tags="$tags_str" \
        -f yank="$pkg:$cur"; then
        ok "CI triggered"
        info "Pantau: gh run watch -R $GH_REPO"
    else
        warn "gagal trigger CI — jalankan manual:"
        warn "  gh workflow run process.yml -R $GH_REPO -f tags=\"$tags_str\" -f yank=\"$pkg:$cur\""
        return 1
    fi

    # 8. Summary
    echo "" >&2
    info "STEP 4/4: selesai"
    ok "Rollback $pkg: $cur → $target"
    info "  Template : $TPL/$pkg/template (version=$tgt_v, revision=$tgt_r)"
    info "  Release  : $cur masih ada (akan di-prune oleh CI setelah index ter-regen)"
    info "  Setelah CI selesai: user baru dapat $target"
    return 0
}

# Interactive picker: cari kandidat rollback dari git history + GitHub releases.
pick_rollback_target(){
    local pkg="$1"
    local cur_v cur_r cur
    cur_v=$(tpl_field "$TPL/$pkg/template" version)
    cur_r=$(tpl_field "$TPL/$pkg/template" revision); cur_r="${cur_r:-1}"
    cur="${cur_v}_${cur_r}"

    local -a versions=()

    # Sumber 1: git log (perubahan template terakhir)
    local tpl_rel="pkg-template/$pkg/template"
    if git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        local commit v r item
        while IFS= read -r commit; do
            local content
            content=$(git -C "$REPO_DIR" show "${commit}:${tpl_rel}" 2>/dev/null) || continue
            v=$(printf '%s\n' "$content" | sed -n 's/^version=//p' | head -1)
            r=$(printf '%s\n' "$content" | sed -n 's/^revision=//p' | head -1)
            [ -n "$v" ] || continue
            item="${v}_${r:-1}"
            [ "$item" = "$cur" ] && continue
            in_list "${versions[*]}" "$item" || versions+=("$item")
        done < <(git -C "$REPO_DIR" log --format="%H" -n 20 -- "$tpl_rel" 2>/dev/null)
    fi

    # Sumber 2: GitHub releases (asset .xbps yang masih ada)
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
        local tag="${HOST_ARCH}" fn vv
        if gh release view "$tag" -R "$GH_REPO" >/dev/null 2>&1; then
            while IFS= read -r fn; do
                if [[ "$fn" =~ ^${pkg}-(.+_([0-9]+))\.(x86_64|noarch)\.xbps$ ]]; then
                    vv="${BASH_REMATCH[1]}"
                    [ "$vv" = "$cur" ] && continue
                    in_list "${versions[*]}" "$vv" || versions+=("$vv")
                fi
            done < <(gh release view "$tag" -R "$GH_REPO" --json assets -q '.assets[].name' 2>/dev/null || true)
        fi
    fi

    if [ ${#versions[@]} -eq 0 ]; then
        err "tidak ada kandidat rollback untuk $pkg (current: $cur)"
        info "Tentukan manual: tools -r $pkg <version>"
        return 1
    fi

    # Sort (rendah → tinggi supaya mudah dibaca)
    if command -v xbps-uhelper >/dev/null 2>&1; then
        local -a sorted=()
        while IFS= read -r item; do sorted+=("$item"); done < <(
            printf '%s\n' "${versions[@]}" | while read -r a; do
                while read -r b; do
                    set +e; o=$(xbps-uhelper cmpver "$a" "$b" 2>/dev/null); r=$?; set -e
                    [ "$o/$r" = "$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null)/0" ] && { echo "$a"; break; }
                done < <(printf '%s\n' "${versions[@]}")
            done | sort -u
        )
        [ ${#sorted[@]} -gt 0 ] && versions=("${sorted[@]}")
    fi

    echo "" >&2
    info "Kandidat rollback untuk $pkg (current: $cur):" >&2
    local i=1 v
    for v in "${versions[@]}"; do
        echo "  [$i] $v" >&2
        i=$((i+1))
    done
    echo "  [m] ketik manual (mis: 1.1.0_1 atau 1.1.0)" >&2

    local ans=""
    read -rp "[?] Pilih: " ans || ans=""
    [ -n "$ans" ] || return 1

    if [ "$ans" = "m" ] || [ "$ans" = "M" ]; then
        read -rp "Versi manual: " ans || ans=""
        [ -n "$ans" ] || return 1
        printf '%s\n' "$ans"
        return 0
    fi

    if [[ "$ans" =~ ^[0-9]+$ ]] && [ "$ans" -ge 1 ] && [ "$ans" -le ${#versions[@]} ]; then
        printf '%s\n' "${versions[$((ans-1))]}"
        return 0
    fi

    # Treat as manual version
    printf '%s\n' "$ans"
}