# Status paket: apakah template sudah dibangun menjadi biner .xbps lokal,
# atau masih template (belum di-build). Sumber kebenaran: $VP/hostdir/binpkgs.
# Tidak memanggil gh — cepat. Untuk status release, lihat log CI / gh release.

cmd_list(){
    [ -d "$TPL" ] || die "folder template tidak ada: $TPL"
    local verbose=0
    local -a want=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -v|--verbose) verbose=1; shift ;;
            -h|--help)    echo "usage: tools -l [-v] [pkg...]" >&2; return 0 ;;
            -*) die "list: opsi tidak dikenal: $1" ;;
            *)  want+=("$1"); shift ;;
        esac
    done

    local -a pkgs=()
    local d n w hit
    for d in "$TPL"/*/; do
        [ -f "$d/template" ] || continue
        n=$(basename "$d"); pkg_safe "$n" || continue
        if [ ${#want[@]} -gt 0 ]; then
            hit=0
            for w in "${want[@]}"; do [ "$w" = "$n" ] && { hit=1; break; }; done
            [ "$hit" = 1 ] || continue
        fi
        pkgs+=("$n")
    done
    [ ${#pkgs[@]} -gt 0 ] || { warn "tidak ada template cocok"; return 1; }
    mapfile -t pkgs < <(printf '%s\n' "${pkgs[@]}" | sort)

    local total=${#pkgs[@]}
    local n_bin=0 n_partial=0 n_tpl=0 n_bad=0
    local pkg a nb ns sup built missing status

    info "Status build lokal (sumber: $VP/hostdir/binpkgs) — $total paket template"
    echo "" >&2

    if [ "$verbose" = 0 ]; then
        printf '%-22s %-10s %s\n' "PACKAGE" "BUILT" "STATUS" >&2
        printf '%-22s %-10s %s\n' "-------" "-----" "------" >&2
        for pkg in "${pkgs[@]}"; do
            mapfile -t sup < <(tpl_supported "$pkg")
            ns=${#sup[@]}; nb=0
            if tpl_is_noarch "$pkg"; then
                ls "$VP"/hostdir/binpkgs/${pkg}-*.noarch.xbps >/dev/null 2>&1 \
                    && nb=$ns
            else
                for a in "${sup[@]}"; do
                    ls "$VP"/hostdir/binpkgs/${pkg}-*.${a}.xbps >/dev/null 2>&1 \
                        && nb=$((nb+1))
                done
            fi
            if [ "$ns" -eq 0 ]; then
                status="no-arch";  n_bad=$((n_bad+1))
            elif [ "$nb" -eq 0 ]; then
                status="template"; n_tpl=$((n_tpl+1))
            elif [ "$nb" -eq "$ns" ]; then
                status="binary";   n_bin=$((n_bin+1))
            else
                status="partial";  n_partial=$((n_partial+1))
            fi
            printf '%-22s %-10s %s\n' "$pkg" "$nb/$ns" "$status" >&2
        done
    else
        for pkg in "${pkgs[@]}"; do
            mapfile -t sup < <(tpl_supported "$pkg")
            ns=${#sup[@]}; nb=0; built=""; missing=""
            if tpl_is_noarch "$pkg"; then
                if ls "$VP"/hostdir/binpkgs/${pkg}-*.noarch.xbps >/dev/null 2>&1; then
                    nb=$ns; built=".noarch (covers all)"
                else
                    missing="${sup[*]}"
                fi
            else
                for a in "${sup[@]}"; do
                    if ls "$VP"/hostdir/binpkgs/${pkg}-*.${a}.xbps >/dev/null 2>&1; then
                        built="$built $a"; nb=$((nb+1))
                    else
                        missing="$missing $a"
                    fi
                done
                built="${built# }"; missing="${missing# }"
            fi
            if [ "$ns" -eq 0 ]; then
                status="no-arch";  n_bad=$((n_bad+1))
            elif [ "$nb" -eq 0 ]; then
                status="template"; n_tpl=$((n_tpl+1))
            elif [ "$nb" -eq "$ns" ]; then
                status="binary";   n_bin=$((n_bin+1))
            else
                status="partial";  n_partial=$((n_partial+1))
            fi
            printf '%s [%s]  %d/%d arch\n' "$pkg" "$status" "$nb" "$ns" >&2
            printf '  supported: %s\n' "${sup[*]:-<none>}" >&2
            [ -n "$built" ]   && printf '  built    : %s\n' "$built"   >&2
            [ -n "$missing" ] && printf '  belum    : %s\n' "$missing" >&2
            echo "" >&2
        done
    fi

    echo "" >&2
    info "Ringkasan: binary $n_bin, partial $n_partial, template $n_tpl, no-arch $n_bad"
}