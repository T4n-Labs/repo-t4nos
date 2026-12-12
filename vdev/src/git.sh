# Tawaran push / PR. Aman tanpa TTY: EOF pada stdin = jawab "tidak".
# Otomatis `pull --rebase` sebelum push untuk mengatasi CI bot yang
# men-push `json/*` lebih dulu (remote bergerak di antara upload & push).
# Selalu mengembalikan 0 — dipanggil setelah upload sukses.
git_offer(){
    local ans="" origin
    read -rp "Git push perubahan sekarang? [y/N] " ans || ans=""
    [[ ${ans,,} == y* ]] || return 0

    # branch aktif
    local branch
    branch=$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
    if [ -z "$branch" ] || [ "$branch" = "HEAD" ]; then
        warn "detached HEAD / tidak ada branch aktif — push dibatalkan"
        warn "  cd \"$REPO_DIR\" && git checkout main, lalu ulangi"
        return 0
    fi

    # info working tree (tidak menghalangi, hanya peringatan)
    if ! git -C "$REPO_DIR" diff --quiet 2>/dev/null \
       || ! git -C "$REPO_DIR" diff --cached --quiet 2>/dev/null; then
        warn "working tree punya perubahan belum di-commit:"
        git -C "$REPO_DIR" status --short >&2
        warn "  → akan di-autostash saat 'pull --rebase'"
        warn "  → jika rebase berhenti karena konflik, autostash TIDAK otomatis"
        warn "    dipulihkan; setelah selesai: git stash list && git stash pop"
    fi

    # fetch (best effort — untuk memutakhirkan @{u})
    git -C "$REPO_DIR" fetch --quiet 2>/dev/null || true

    # branch baru: belum ada upstream → push -u origin <branch>
    if ! git -C "$REPO_DIR" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1; then
        info "branch '$branch' belum punya upstream — push -u origin $branch"
        local po pr
        po=$(git -C "$REPO_DIR" push -u origin "$branch" 2>&1); pr=$?
        echo "$po" >&2
        if [ "$pr" -eq 0 ]; then
            ok "push sukses (branch '$branch' terdaftar di origin)"
        else
            warn "push gagal (exit $pr)"
        fi
        _git_offer_pr "$branch"
        return 0
    fi

    # pull --rebase + push, retry hingga 3x (CI bisa push lagi di sela)
    local attempt=1 max=3 push_ok=0 push_out push_rc
    while [ "$attempt" -le "$max" ]; do
        info "pull --rebase (percobaan $attempt/$max)..."
        local po pr
        po=$(git -C "$REPO_DIR" pull --rebase --autostash 2>&1); pr=$?
        echo "$po" >&2
        if [ "$pr" -ne 0 ]; then
            warn "pull --rebase gagal — kemungkinan konflik"
            warn "Selesaikan manual:"
            warn "  cd \"$REPO_DIR\" && git status"
            warn "  # perbaiki konflik → git add -A && git rebase --continue"
            warn "  git push"
            warn "  git stash list && git stash pop   # jika ada autostash tertinggal"
            return 0
        fi

        push_out=$(git -C "$REPO_DIR" push 2>&1); push_rc=$?
        echo "$push_out" >&2
        if [ "$push_rc" -eq 0 ]; then
            if echo "$push_out" | grep -qi "everything up-to-date"; then
                info "sudah sinkron dengan remote"
            else
                ok "push sukses (percobaan $attempt/$max)"
            fi
            push_ok=1
            break
        fi

        warn "push ditolak (remote bergerak), ulangi dalam 2 detik..."
        attempt=$((attempt + 1))
        sleep 2
    done

    if [ "$push_ok" != 1 ]; then
        warn "push gagal setelah $max percobaan"
        warn "Selesaikan manual: cd \"$REPO_DIR\" && git pull --rebase && git push"
    fi

    _git_offer_pr "$branch"
    return 0
}

# Tawaran PR — hanya jika `origin` BUKAN repo resmi (yaitu fork).
_git_offer_pr(){
    local branch="${1:-}" origin
    origin=$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null || echo "")
    case "$origin" in
        *"$GH_REPO"*) return 0 ;;
    esac
    local ans=""
    read -rp "Buka Pull Request dari '$branch' ke $GH_REPO? [y/N] " ans || ans=""
    if [[ ${ans,,} == y* ]]; then
        gh pr create --repo "$GH_REPO" --fill || warn "gh pr create gagal"
    fi
    return 0
}