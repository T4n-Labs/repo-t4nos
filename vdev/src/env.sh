# Environment build: clone, bootstrap, sync template, flag xbps-src.

# === Helper: butuh qemu? ===
# Native (arch sama) atau native-32 (i686 di x86_64) → tidak butuh qemu.
# Selain itu → butuh qemu user-mode.
_bootstrap_needs_qemu(){
    local target="$1"
    local hb="${HOST_ARCH%-musl}" tb="${target%-musl}"
    if [ "$hb" = "$tb" ]; then return 1; fi
    if [ "$tb" = i686 ] && [ "$hb" = x86_64 ]; then return 1; fi
    return 0
}

# === Helper: pastikan qemu-user-static aktif (install jika perlu) ===
# Return 0 jika sudah aktif, 1 jika tidak tersedia / gagal install.
_ensure_qemu(){
    # === 1. Cek cepat: sudah aktif? ===
    if [ "${T4N_FORCE_QEMU:-0}" != 1 ] && \
       [ -e /proc/sys/fs/binfmt_misc/register ] && \
       ls /proc/sys/fs/binfmt_misc/qemu-* >/dev/null 2>&1; then
        ok "qemu-user handler sudah aktif"
        return 0
    fi

    # === 2. Install binary qemu-user jika belum ada ===
    local need_install=0
    [ -x /usr/bin/qemu-aarch64-static ] || need_install=1
    [ -x /usr/bin/qemu-arm-static ]     || need_install=1

    if [ "$need_install" = 1 ]; then
        if [ "${T4N_YES:-0}" != 1 ]; then
            warn "Butuh binary qemu-user-aarch64 & qemu-user-arm (~50 MB total)."
            local ans=""
            read -rp "Install sekarang? [Y/n] " ans || ans=""
            case "${ans,,}" in n|no) return 1 ;; esac
        fi
        info "Install qemu-user-aarch64 & qemu-user-arm..."
        sudo xbps-remove -Ry qemu-user-static 2>/dev/null || true
        if ! sudo xbps-install -Sy qemu-user-aarch64 qemu-user-arm; then
            err "gagal install qemu-user-aarch64/qemu-user-arm"
            return 1
        fi
    fi

    # === 3. Pilih Mode ===
    local mode="t"
    if [ "${T4N_YES:-0}" != 1 ]; then
        echo ""
        info "Pilih mode aktivasi QEMU handler (binfmt_misc):"
        echo "  [t] Temporary — mount & register sekarang (HILANG saat reboot)."
        echo "                  Cocok untuk laptop/PC daily driver."
        echo "  [p] Permanent — buat service runit (otomatis saat boot)."
        echo "                  Cocok untuk VPS/server yang jarang reboot."
        local ans=""
        read -rp "Pilihan [t/p] (default: t): " ans || ans=""
        case "${ans,,}" in
            p|perm|permanent) mode="p" ;;
        esac
    fi

    # === 4. Eksekusi ===
    if [ "$mode" = "p" ]; then
        info "Mengaktifkan binfmt_misc secara PERMANEN via service runit..."
        
        # Matikan service lama jika ada (bersih-bersih)
        sudo rm -f /var/service/t4n-binfmt 2>/dev/null || true
        sleep 1 
        
        sudo mkdir -p /etc/sv/t4n-binfmt
        sudo tee /etc/sv/t4n-binfmt/run >/dev/null <<'EOF'
#!/bin/sh
if [ ! -e /proc/sys/fs/binfmt_misc/register ]; then
    modprobe binfmt_misc 2>/dev/null || true
    mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
fi
if [ -x /usr/bin/qemu-aarch64-static ] && [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    printf ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-aarch64-static:CF\n' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
fi
if [ -x /usr/bin/qemu-arm-static ] && [ ! -e /proc/sys/fs/binfmt_misc/qemu-arm ]; then
    printf ':qemu-arm:M::\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-arm-static:CF\n' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
fi
exec pause
EOF
        sudo chmod +x /etc/sv/t4n-binfmt/run
        
        # Aktifkan via symlink (runsvdir akan otomatis menjalankannya)
        sudo ln -sf /etc/sv/t4n-binfmt /var/service/

        # Polling: tunggu hingga 10 detik (20 x 0.5s)
        local i=0
        while [ $i -lt 20 ]; do
            if [ -e /proc/sys/fs/binfmt_misc/register ] && ls /proc/sys/fs/binfmt_misc/qemu-* >/dev/null 2>&1; then
                break
            fi
            sleep 0.5
            i=$((i+1))
        done

    else
        info "Mengaktifkan binfmt_misc secara TEMPORARY..."
        sudo modprobe binfmt_misc 2>/dev/null || true
        sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true

        _qemu_register_inline(){
            local name="$1" magic="$2" mask="$3" interp="$4"
            if [ -e "/proc/sys/fs/binfmt_misc/$name" ]; then return 0; fi
            local line=":$name:M::${magic}:${mask}:${interp}:CF"
            printf '%s\n' "$line" | sudo tee /proc/sys/fs/binfmt_misc/register >/dev/null 2>&1
        }
        _qemu_register_inline "qemu-aarch64" \
            '\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00' \
            '\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff' \
            '/usr/bin/qemu-aarch64-static'
        _qemu_register_inline "qemu-arm" \
            '\x7fELF\x01\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x28\x00' \
            '\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff' \
            '/usr/bin/qemu-arm-static'
    fi

    # === 5. Verifikasi Final ===
    if [ -e /proc/sys/fs/binfmt_misc/register ] && ls /proc/sys/fs/binfmt_misc/qemu-* >/dev/null 2>&1; then
        ok "qemu-user handler aktif (mode: $mode)"
        return 0
    fi
    err "qemu-user handler gagal diaktifkan"
    return 1
}

# === Helper: pastikan cross-toolchain untuk target ada di masterdir host ===
# Return 0 jika sudah ada atau berhasil di-build; 1 jika gagal / tidak tersedia di repo.
# Cek apakah cross-toolchain sudah dibuild (ada di hostdir/binpkgs).
# xbps-src akan otomatis menginstallnya ke masterdir host saat dipakai.
_ensure_cross_toolchain(){
    local target="$1" cpkg
    cpkg=$(cross_pkg_for "$target" 2>/dev/null) || return 0  # native, tidak butuh cross
    [ -n "$cpkg" ] || return 0

    # Sudah dibuild? Cek file .xbps di hostdir/binpkgs
    if ls "$VP"/hostdir/binpkgs/${cpkg}-*.xbps >/dev/null 2>&1; then
        info "$target → $cpkg sudah dibuild"
        return 0
    fi

    # Tersedia di repo host?
    if ! xbps-query -R "$cpkg" >/dev/null 2>&1; then
        warn "$cpkg TIDAK tersedia di repo host — cross build $target akan gagal"
        return 1
    fi

    info "Build cross-toolchain: $cpkg (bisa 30-90 menit)..."
    if (cd "$VP" && ./xbps-src -A "$HOST_ARCH" pkg "$cpkg"); then
        ok "$cpkg selesai"
        return 0
    else
        err "$cpkg gagal di-build"
        return 1
    fi
}

# === Setup lengkap, idempoten, otomatis ===
cmd_setup(){
    # 1. Clone / update void-packages
    if [ -d "$VP/.git" ]; then
        ok "void-packages sudah ada"
        if [ -f "$VP/.git/shallow" ]; then
            info "Clone shallow terdeteksi — mengambil history penuh (bisa lama)..."
            (cd "$VP" && git fetch --unshallow) || warn "unshallow gagal, lanjut dengan yang ada"
        fi
    else
        info "Clone void-packages (full history, bisa >1 GB dan lama)..."
        git clone https://github.com/void-linux/void-packages "$VP" \
            || die "clone void-packages gagal"
    fi

    # FIXED: pastikan xbps-src executable (kadang hilang karena core.fileMode=false)
    if [ ! -x "$VP/xbps-src" ]; then
        if [ -f "$VP/xbps-src" ]; then
            warn "xbps-src tidak executable — chmod +x"
            chmod +x "$VP/xbps-src" || die "gagal chmod +x $VP/xbps-src"
        else
            die "xbps-src tidak ditemukan di $VP — clone rusak"
        fi
    fi

    # 2. Bootstrap HOST arch DULU (native — tidak butuh qemu)
    info "Tahap 1/5: bootstrap host arch ($HOST_ARCH)..."
    local mdir_host="$VP/masterdir-$HOST_ARCH"
    if [ -x "$mdir_host/usr/bin/xbps-uhelper" ]; then
        ok "masterdir-$HOST_ARCH sudah ada & valid"
    elif [ -d "$mdir_host" ]; then
        warn "masterdir-$HOST_ARCH PARTIAL — menghapus & rebuild..."
        chmod -R u+w "$mdir_host" 2>/dev/null || true
        rm -rf "$mdir_host"
        info "binary-bootstrap $HOST_ARCH (bisa 5-15 menit)..."
        (cd "$VP" && ./xbps-src -A "$HOST_ARCH" binary-bootstrap) \
            || die "bootstrap host ($HOST_ARCH) gagal — setup dibatalkan"
        ok "masterdir-$HOST_ARCH siap"
    else
        info "binary-bootstrap $HOST_ARCH (bisa 5-15 menit)..."
        (cd "$VP" && ./xbps-src -A "$HOST_ARCH" binary-bootstrap) \
            || die "bootstrap host ($HOST_ARCH) gagal — setup dibatalkan"
        ok "masterdir-$HOST_ARCH siap"
    fi

    # 3. Enable restricted packages
    info "Tahap 2/5: enable XBPS_ALLOW_RESTRICTED..."
    local conf="$VP/etc/conf"
    if grep -q "^XBPS_ALLOW_RESTRICTED=yes" "$conf" 2>/dev/null; then
        ok "XBPS_ALLOW_RESTRICTED=yes sudah aktif"
    else
        mkdir -p "$VP/etc"
        if [ -s "$conf" ] && [ -n "$(tail -c1 "$conf")" ]; then echo >> "$conf"; fi
        echo "XBPS_ALLOW_RESTRICTED=yes" >> "$conf"
        ok "XBPS_ALLOW_RESTRICTED=yes diaktifkan"
    fi

    # 4. Prep-cross: qemu + cross-vpkg-dummy + cross-toolchain
    info "Tahap 3/5: prep-cross (qemu + cross-toolchain)..."
    local qemu_ok=0
    if _ensure_qemu; then
        qemu_ok=1
    else
        warn "qemu tidak tersedia — arch ARM (aarch64/armv6l/armv7l) akan di-skip"
    fi

    # cross-vpkg-dummy (placeholder internal xbps-src) — hanya jika qemu OK
    if [ "$qemu_ok" = 1 ]; then
        info "Build cross-vpkg-dummy..."
        (cd "$VP" && ./xbps-src -A "$HOST_ARCH" pkg cross-vpkg-dummy) \
            || warn "cross-vpkg-dummy gagal — cross build mungkin tidak jalan"
    fi

    # Tanya sekali untuk cross-toolchain (heavy). T4N_YES=1 lewati prompt.
    local build_cross=0
    if [ "$qemu_ok" = 1 ]; then
        if [ "${T4N_YES:-0}" = 1 ]; then
            build_cross=1
        else
            warn "Cross-toolchain untuk ARM butuh ~30-90 menit per triplet."
            warn "Total bisa 2-4 jam untuk armv6l, armv7l, aarch64 (glibc+musl)."
            local ans=""
            read -rp "Build cross-toolchain sekarang? [Y/n] " ans || ans=""
            case "${ans,,}" in
                n|no) build_cross=0 ;;
                *)    build_cross=1 ;;
            esac
        fi
    fi

    if [ "$build_cross" = 1 ]; then
        local target
        for target in "${ALL[@]}"; do
            _bootstrap_needs_qemu "$target" || continue
            _ensure_cross_toolchain "$target" || warn "cross-toolchain $target belum siap"
        done
    else
        info "cross-toolchain dilewati — jalankan: tools --prep-cross"
    fi

    # 5. Bootstrap arch lain
    info "Tahap 4/5: bootstrap arsitektur lain..."
    local arch ok_count=0 fail_count=0 skip_count=0 qemu_skip=0 partial=0
    for arch in "${ALL[@]}"; do
        [ "$arch" = "$HOST_ARCH" ] && continue
        local mdir="$VP/masterdir-$arch"

        # FIXED: Cek bootstrap valid (xbps-uhelper ada), bukan hanya folder ada.
        if [ -x "$mdir/usr/bin/xbps-uhelper" ]; then
            info "masterdir-$arch sudah ada & valid — dilewati"
            skip_count=$((skip_count+1)); continue
        elif [ -d "$mdir" ]; then
            warn "masterdir-$arch PARTIAL (bootstrap gagal sebelumnya) — menghapus & rebuild..."
            chmod -R u+w "$mdir" 2>/dev/null || true
            rm -rf "$mdir"
        fi

        if _bootstrap_needs_qemu "$arch" && [ "$qemu_ok" != 1 ]; then
            warn "skip masterdir-$arch: butuh qemu yang tidak tersedia"
            qemu_skip=$((qemu_skip+1)); continue
        fi
        info "binary-bootstrap $arch (bisa 5-15 menit)..."
        if (cd "$VP" && ./xbps-src -A "$arch" binary-bootstrap); then
            ok "masterdir-$arch siap"; ok_count=$((ok_count+1))
        else
            warn "masterdir-$arch gagal di-bootstrap"; fail_count=$((fail_count+1))
            # Deteksi Exec format (kemungkinan qemu hilang di tengah jalan)
            [ -d "$mdir" ] && [ ! -x "$mdir/usr/bin/xbps-uhelper" ] && partial=$((partial+1))
        fi
    done

    # 6. Ringkasan
    info "Tahap 5/5: ringkasan setup"
    info "  Host ($HOST_ARCH)       : siap"
    info "  Arch lain dibuat        : $ok_count"
    info "  Arch sudah ada          : $skip_count"
    info "  Arch di-skip (no qemu)  : $qemu_skip"
    info "  Arch gagal              : $fail_count"

    if [ "$qemu_skip" -gt 0 ]; then
        warn "Beberapa arch di-skip karena qemu tidak tersedia."
        warn "  → install qemu lalu ulangi: tools --setup"
        return 1
    fi
    if [ "$fail_count" -gt 0 ]; then
        warn "Beberapa arch gagal di-bootstrap."
        [ "$partial" -gt 0 ] && \
            warn "  Kemungkinan masterdir partial — bersihkan: tools -z --yes && tools -s"
        return 1
    fi
    ok "Setup lengkap: semua 9 arsitektur siap"
    return 0
}

# === prep-cross standalone (idempoten; aman diulang) ===
cmd_prep_cross(){
    [ -d "$VP/.git" ] || die "void-packages belum di-setup. Jalankan: tools --setup"
    local rc=0

    info "Cek qemu-user-static..."
    local qemu_ok=0
    if _ensure_qemu; then qemu_ok=1; else rc=1; fi

    if [ "$qemu_ok" = 1 ]; then
        info "Build cross-vpkg-dummy..."
        (cd "$VP" && ./xbps-src -A "$HOST_ARCH" pkg cross-vpkg-dummy) \
            || { warn "cross-vpkg-dummy gagal"; rc=1; }
    fi

    # Verifikasi ketersediaan cross-toolchain di repo
    info "Verifikasi cross-toolchain di repo host..."
    local target pkg
    for target in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
        pkg=$(cross_pkg_for "$target") || continue
        if xbps-query -R "$pkg" >/dev/null 2>&1; then
            ok "$target → $pkg tersedia di repo"
        else
            warn "$target → $pkg TIDAK di repo (cross build akan gagal)"
            rc=1
        fi
    done

    if [ "$qemu_ok" = 1 ]; then
        info "Build cross-toolchain yang belum ada..."
        local target
        for target in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
            _ensure_cross_toolchain "$target" || rc=1
        done
    fi

    [ "$rc" -eq 0 ] && ok "prep-cross: semua siap" || warn "prep-cross: ada item yang perlu diselesaikan"
    return $rc
}

cmd_doctor(){
    [ -d "$VP/.git" ] || { err "void-packages belum di-setup"; return 1; }
    {
        echo "=== Host ==="
        echo "  HOST_ARCH = $HOST_ARCH"
        echo "  REPO_DIR  = $REPO_DIR"
        echo "  VP        = $VP"
        if [ -x "$VP/xbps-src" ]; then
            echo "  XBPS-SRC  = ✓ xbps-src executable"
        elif [ -f "$VP/xbps-src" ]; then
            echo "  XBPS-SRC  = ! xbps-src ADA tapi tidak executable — jalankan: chmod +x $VP/xbps-src"
        else
            echo "  XBPS-SRC  = ✗ xbps-src tidak ditemukan"
        fi
        echo ""

        echo "=== QEMU user-mode (binfmt_misc) ==="
        if [ -e /proc/sys/fs/binfmt_misc/register ]; then
            echo "  ✓ binfmt_misc mounted di /proc/sys/fs/binfmt_misc"
        else
            echo "  ✗ binfmt_misc tidak ter-mount"
        fi
        if [ -x /usr/bin/qemu-aarch64-static ] && [ -x /usr/bin/qemu-arm-static ]; then
            echo "  ✓ qemu-aarch64-static & qemu-arm-static tersedia"
        else
            echo "  ✗ qemu-static binary tidak lengkap"
        fi
        if ls /proc/sys/fs/binfmt_misc/qemu-* >/dev/null 2>&1; then
            echo "  ✓ handler qemu-* terdaftar"
            if [ -e /var/service/t4n-binfmt ]; then
                if sudo sv status t4n-binfmt 2>/dev/null | grep -q '^run:'; then
                    echo "    (mode: PERMANEN — service runit aktif)"
                else
                    echo "    (mode: PERMANEN — service ADA tapi MATI!)"
                fi
            else
                echo "    (mode: TEMPORARY — akan hilang saat reboot)"
            fi
        else
            echo "  ✗ handler qemu-* belum terdaftar"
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

        echo "=== Cross-toolchain di hostdir/binpkgs ==="
        local cpkg
        for target in aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl; do
            cpkg=$(cross_pkg_for "$target") || continue
            if ls "$VP"/hostdir/binpkgs/${cpkg}-*.xbps >/dev/null 2>&1; then
                printf '  ✓ %-14s → %s\n' "$target" "$cpkg"
            else
                printf '  ✗ %-14s → belum dibuild (tools --prep-cross)\n' "$target"
            fi
        done
        echo ""

        echo "=== Masterdir ==="
        local mdir arch
        for arch in "${ALL[@]}"; do
            mdir="$VP/masterdir-$arch"
            if [ -d "$mdir" ]; then
                if [ -x "$mdir/usr/bin/xbps-uhelper" ]; then
                    printf '  ✓ %s\n' "$arch"
                else
                    printf '  ! %s (partial — bootstrap belum selesai)\n' "$arch"
                fi
            else
                printf '  ✗ %s (belum di-bootstrap)\n' "$arch"
            fi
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
        if [ -d "$VP/srcpkgs/cross-vpkg-dummy" ]; then
            echo "  ✓ srcpkgs/cross-vpkg-dummy tersedia"
        else
            echo "  ✗ srcpkgs/cross-vpkg-dummy hilang"
        fi
        if ls "$VP"/hostdir/binpkgs/bootstrap/cross-vpkg-dummy*.xbps >/dev/null 2>&1 || \
           ls "$VP"/hostdir/binpkgs/cross-vpkg-dummy*.xbps >/dev/null 2>&1; then
            echo "  ✓ cross-vpkg-dummy sudah dibuild (di hostdir/binpkgs/bootstrap)"
        else
            echo "  ! cross-vpkg-dummy belum dibuild (jalankan: tools --prep-cross)"
        fi
    } >&2
}

ensure_env(){
    if [ -d "$VP/.git" ] && [ -x "$VP/xbps-src" ] && [ -x "$VP/masterdir-$HOST_ARCH/usr/bin/xbps-uhelper" ] \
       && grep -q "^XBPS_ALLOW_RESTRICTED=yes" "$VP/etc/conf" 2>/dev/null; then
        return 0
    fi
    cmd_setup || warn "setup belum sempurna — lanjut dengan yang ada"
    return 0
}

# cmd_sync, cmd_update, cmd_clean, cmd_zap, _staged_*, tpl_stage*, fix_run*, flags_for,
# masterdir_for_target, clean_arch_builddir — TIDAK BERUBAH dari versi sebelumnya.
# Salin dari file sebelumnya (tidak ada perubahan).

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

# Hapus konfigurasi yang dilakukan oleh setup & prep-cross.
# Memberikan opsi interaktif untuk memilih komponen mana yang ingin dihapus.
# Mencakup:
#   1. Service runit t4n-binfmt (jika ada)
#   2. Mount binfmt_misc (jika ada)
#   3. Package qemu-user-aarch64, qemu-user-arm, qemu-user-static
#   4. void-packages (clone + masterdir + hostdir)
cmd_remove(){
    local do_svc=0 do_mount=0 do_pkg=0 do_vp=0
    local ans=""

    # Tangkap mode -y / --yes
    if [ "${1:-}" = "-y" ] || [ "${1:-}" = "--yes" ]; then
        do_svc=1; do_mount=1; do_pkg=1; do_vp=1
        info "Mode --yes: memilih semua komponen (1, 2, 3, 4)"
    else
        echo "" >&2
        info "Pilih apa yang ingin dihapus (pisahkan dengan spasi, contoh: 1 3 4):"
        echo "  1) Service runit t4n-binfmt" >&2
        echo "  2) Mount binfmt_misc" >&2
        echo "  3) Package QEMU (qemu-user-*)" >&2
        echo "  4) void-packages (clone + masterdir + hostdir)" >&2
        echo "  5) Kombinasi (ketik nomor, contoh: 1 2 4)" >&2
        echo "  6) Semua (Hapus 1, 2, 3, 4)" >&2
        read -rp "Pilihan [default: 6]: " ans || ans=""
        ans="${ans:-6}"

        if [[ " $ans " == *" 5 "* ]]; then
            read -rp "Ketik nomor kombinasi (misal: 1 2 4): " ans || ans=""
        fi

        if [[ " $ans " == *" 6 "* ]]; then
            do_svc=1; do_mount=1; do_pkg=1; do_vp=1
        else
            local n
            for n in $ans; do
                case "$n" in
                    1) do_svc=1 ;;
                    2) do_mount=1 ;;
                    3) do_pkg=1 ;;
                    4) do_vp=1 ;;
                    *) warn "Pilihan tidak dikenal: $n" ;;
                esac
            done
        fi
    fi

    if [ "$do_svc" = 0 ] && [ "$do_mount" = 0 ] && [ "$do_pkg" = 0 ] && [ "$do_vp" = 0 ]; then
        info "Tidak ada yang dipilih. Dibatalkan."
        return 1
    fi

    info "Memulai proses penghapusan..."

    # 1. Hapus Service Runit
    if [ "$do_svc" = 1 ]; then
        if [ -e /var/service/t4n-binfmt ]; then
            info "Menghapus service runit t4n-binfmt..."
            sudo rm -f /var/service/t4n-binfmt 2>/dev/null || true
            sleep 1
            sudo rm -rf /etc/sv/t4n-binfmt 2>/dev/null || true
            ok "Service t4n-binfmt dihapus"
        else
            info "Service t4n-binfmt tidak ditemukan (skip)"
        fi
    fi

    # 2. Unmount binfmt_misc
    if [ "$do_mount" = 1 ]; then
        if grep -qs binfmt_misc /proc/mounts; then
            info "Unmount binfmt_misc..."
            sudo umount /proc/sys/fs/binfmt_misc 2>/dev/null || true
            ok "binfmt_misc di-unmount"
        else
            info "binfmt_misc tidak ter-mount (skip)"
        fi
    fi

    # 3. Hapus Package QEMU
    if [ "$do_pkg" = 1 ]; then
        if xbps-query qemu >/dev/null 2>&1; then
            # QEMU sistem terdeteksi — BERBAHAYA
            warn "======================================================================"
            warn "PERINGATAN: Package 'qemu' (sistem) terinstal dan bergantung pada 'qemu-user'."
            warn "Dampak: Menghapus QEMU user-mode akan merusak package 'qemu' sistem Anda."
            warn "        Fitur virtualisasi (KVM / qemu-system) di laptop ini akan rusak."
            warn "Solusi: Jika tetap ingin menghapus, hapus 'qemu' sistem juga secara manual:"
            warn "  sudo xbps-remove -Ry qemu qemu-user qemu-user-aarch64 qemu-user-arm"
            warn "Atau abaikan (QEMU user-mode tidak akan mengganggu T4n OS)."
            warn "======================================================================"

            # FIX: Selalu tanya, termasuk di mode -y. Default: skip (n) jika EOF.
            local q_ans=""
            read -rp "Tetap hapus QEMU sekarang? (RISIKO: Sistem Rusak) [y/N] " q_ans || q_ans=""
            if [[ ${q_ans,,} == y* ]]; then
                info "Menghapus QEMU (qemu, qemu-user, qemu-user-aarch64, qemu-user-arm)..."
                if sudo xbps-remove -Ry qemu qemu-user qemu-user-aarch64 qemu-user-arm qemu-user-static; then
                    ok "Package QEMU dihapus (sistem mungkin perlu diperbaiki)"
                else
                    warn "Gagal menghapus sebagian package QEMU"
                fi
            else
                info "Penghapusan QEMU dibatalkan (demi keamanan sistem)."
            fi
        else
            # Aman: QEMU sistem tidak ada
            local pkgs_to_remove=""
            local p
            for p in qemu-user qemu-user-aarch64 qemu-user-arm qemu-user-static; do
                if xbps-query "$p" >/dev/null 2>&1; then
                    pkgs_to_remove="$pkgs_to_remove $p"
                fi
            done
            if [ -n "$pkgs_to_remove" ]; then
                info "Menghapus package:$pkgs_to_remove..."
                if sudo xbps-remove -Ry $pkgs_to_remove; then
                    ok "Package qemu dihapus"
                else
                    warn "Gagal menghapus sebagian package qemu"
                fi
            else
                info "Package qemu tidak ditemukan (skip)"
            fi
        fi
    fi

    # 4. Hapus void-packages
    if [ "$do_vp" = 1 ]; then
        if [ -d "$VP" ]; then
            [ -n "$VP" ] && [ "$VP" != "/" ] || die "VP path tidak valid"
            info "Menghapus $VP (bisa lama untuk disk lambat)..."
            chmod -R u+w "$VP" 2>/dev/null || true
            if rm -rf "${VP:?}"; then
                ok "void-packages dihapus total"
            else
                die "Gagal menghapus $VP"
            fi
        else
            info "void-packages tidak ditemukan (skip)"
        fi
    fi

    info "Proses penghapusan selesai."
    return 0
}