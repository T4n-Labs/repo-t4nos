menu_upload_version(){
    local pkg="$1"
    local cur_pub; cur_pub=$(_published_current "$pkg")
    local -a vers=(); mapfile -t vers < <(_local_versions "$pkg")
    [ ${#vers[@]} -gt 0 ] || { warn "tidak ada versi lokal untuk $pkg di $VP/hostdir/binpkgs"; return 1; }

    local -a raw=() item
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        in_list "${raw[*]}" "$item" || raw+=("$item")
    done < <(printf '%s\n' "${vers[@]}" | sort -u)

    local -a sorted=() tmp=() x y ins
    for x in "${raw[@]}"; do
        ins=0; tmp=()
        for y in "${sorted[@]}"; do
            if [ "$ins" = 0 ] && _gt "$y" "$x"; then tmp+=("$x"); ins=1; fi
            tmp+=("$y")
        done
        [ "$ins" = 0 ] && tmp+=("$x")
        sorted=("${tmp[@]}")
    done
    vers=("${sorted[@]}")

    local -a disp=()
    local v
    for v in "${vers[@]}"; do
        if [ "$v" = "$cur_pub" ]; then disp+=("$v (current)"); else disp+=("$v"); fi
    done

    _GRID=("${disp[@]}")
    local page=1 pages=$(( (${#vers[@]}+_PAGE-1)/_PAGE ))
    local ans tok i out="" rc
    while :; do
        _grid_show "Version(Currents : ${cur_pub:-belum ada})" "$page"
        
        _read_prompt "[?] Nomor (pisah spasi) / version / n p q: " ans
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
                [ "$i" -ge 0 ] && [ "$i" -lt ${#vers[@]} ] && pick="${vers[$i]}"
            else
                [[ "$tok" =~ _[0-9]+$ ]] || tok="${tok}_1"
                pick="$tok"
            fi
            [ -n "$pick" ] || { warn "pilihan '$tok' diabaikan" >&2; continue; }
            in_list "$out" "$pick" || out="$out $pick"
        done
        if [ -n "$out" ]; then printf '%s\n' $out; return 0; fi
        warn "tidak ada versi valid dipilih" >&2
    done
}

route_tags(){
    local fn="$1" arch="$2" sup="$3" out=() x
    if [ "$arch" = noarch ]; then printf '%s\n' $sup; return 0; fi
    for x in $sup; do if [ "$x" = "$arch" ]; then out+=("$x"); fi; done
    if [ ${#out[@]} -gt 0 ]; then printf '%s\n' "${out[@]}"; fi
    return 0
}

cmd_upload(){
    need gh
    local pkgs=("$@")
    if [ ${#pkgs[@]} -eq 0 ]; then mapfile -t pkgs < <(menu_pkg); fi
    [ ${#pkgs[@]} -gt 0 ] || die "tidak ada package"

    if ! gh auth status >/dev/null 2>&1; then
        err "gh belum terautentikasi — jalankan: gh auth login (upload & trigger dilewati)"
        git_offer; return 1
    fi
    local can_push
    if ! can_push=$(gh api "repos/$GH_REPO" --jq '.permissions.push' 2>&1); then
        err "gagal memeriksa izin ke $GH_REPO: $can_push"
        return 1
    fi
    if [ "$can_push" != true ]; then
        warn "Tidak punya akses write ke $GH_REPO — upload & trigger dilewati."
        info "Biner akan di-build dan di-upload maintainer setelah PR di-merge."
        git_offer; return
    fi

    local touched="" pkg t v rv names fn base arch sup n up x tags
    shopt -s nullglob
    for pkg in "${pkgs[@]}"; do
        pkg_safe "$pkg" || { warn "nama paket tidak aman, skip: $pkg"; continue; }
        t="$TPL/$pkg/template"; [ -f "$t" ] || { warn "template hilang: $pkg"; continue; }

        local target_ver="${T4N_UPLOAD_VERSION:-}"
        if [ -z "$target_ver" ]; then
            local -a local_vers=(); mapfile -t local_vers < <(_local_versions "$pkg" | sort -u)
            [ ${#local_vers[@]} -gt 0 ] || die "tidak ada biner lokal untuk $pkg (build dulu?)"
            if [ ${#local_vers[@]} -eq 1 ]; then
                target_ver="${local_vers[0]}"
            else
                local -a sel_v=()
                mapfile -t sel_v < <(menu_upload_version "$pkg")
                [ ${#sel_v[@]} -eq 1 ] || die "upload: pilih TEPAT satu versi untuk $pkg"
                target_ver="${sel_v[0]}"
            fi
        fi

        v="${target_ver%_*}"; rv="${target_ver#*_}"
        names="$pkg
$(tpl_subpkgs "$t" "$pkg")"
        sup=$(tpl_supported "$pkg" | xargs)
        up=0
        for f in "$VP"/hostdir/binpkgs/*.xbps; do
            fn=$(basename "$f"); base="${fn%.xbps}"; arch="${base##*.}"
            name_safe "$fn" || { warn "nama asset tidak aman, skip: $fn"; continue; }
            n=$(xbps-uhelper getpkgname "${base%.*}") || continue
            printf '%s\n' "$names" | grep -qxF "$n" || continue
            case "$fn" in *"-${v}_${rv}."*) ;; *) warn "versi lain, skip: $fn"; continue ;; esac
            tags=$(route_tags "$fn" "$arch" "$sup") || tags=""
            [ -n "$tags" ] || { warn "$arch di luar archs: $fn"; continue; }

            if [ -n "${T4N_ROLLBACK_ARCHS:-}" ] && [ "$arch" != "noarch" ]; then
                if ! in_list "$T4N_ROLLBACK_ARCHS" "$arch"; then
                    info "skip $fn (arch $arch bukan target rollback)"
                    continue
                fi
            fi

            for x in $tags; do
                gh release view "$x" -R "$GH_REPO" >/dev/null 2>&1 \
                  || gh release create "$x" -R "$GH_REPO" --prerelease --title "repository T4nOS for $x"
                gh release upload "$x" "$f" -R "$GH_REPO" --clobber
                ok "↑ $x/$fn"; up=$((up+1))
                in_list "$touched" "$x" || touched="$touched $x"
            done
        done
        [ "$up" -gt 0 ] || warn "$pkg: tidak ada biner cocok (build dulu?)"
    done

    if [ -n "$touched" ]; then
        if [ "${T4N_SKIP_CI_TRIGGER:-0}" = 1 ]; then
            info "T4N_SKIP_CI_TRIGGER=1 → trigger CI dilewati (dipicu manual oleh rollback)"
        else
            info "Trigger workflow sekali untuk:$touched"
            if gh workflow run process.yml -R "$GH_REPO" -f tags="$(echo $touched | xargs)"; then
                ok "Signing/index jalan di CI."
                _watch_ci_prompt
            else
                warn "Gagal trigger CI"
            fi
        fi
    fi

    git_offer
}