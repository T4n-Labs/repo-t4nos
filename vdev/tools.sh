#!/usr/bin/env bash
# T4n OS — developer tool. Entry point tipis; logika ada di src/.
set -euo pipefail

# FIXED: Trap SIGINT (CTRL+C) agar tidak memicu read I/O error dan langsung exit
trap 'echo -e "\n[!] Dibatalkan." >&2; exit 130' INT

_self="${BASH_SOURCE[0]}"
while [ -L "$_self" ]; do
    _dir="$(cd -P "$(dirname "$_self")" && pwd)"
    _self="$(readlink "$_self")"
    case "$_self" in /*) ;; *) _self="$_dir/$_self" ;; esac
done
VDEV_DIR="$(cd -P "$(dirname "$_self")" && pwd)"
unset _self _dir

for _m in common template env build upload git search rollback list; do
    # shellcheck source=/dev/null
    . "$VDEV_DIR/src/$_m.sh"
done
unset _m

usage(){
cat >&2 <<EOF
  T4n OS developer tool (xbps-src)
    -s,  --setup              clone void-packages + bootstrap 9 archs + prep-cross
    -pc, --prep-cross         siapkan qemu + cross-toolchain (idempoten)
    -dr, --doctor             diagnosa environment (qemu, cross, masterdir)
    -sy, --sync               git pull + salin template baru/berubah
    -U,  --update             xbps-src bootstrap-update untuk tiap masterdir
    -b,  --build [pkg...] [-a arch...|all|'x86_64*']
    -f,  --force [pkg...] [-a arch...|all|'x86_64*']
                                force rebuild (xbps-src -f)
    -c,  --clean              jalankan xbps-src clean (semua masterdir)
    -z,  --zap [-y]           xbps-src zap (semua masterdir)
    -rm, --remove [-y]        hapus konfigurasi setup/prep-cross (interaktif)
    -u,  --upload [pkg...] [-a arch...|all]
                                upload ke tag + trigger CI, lalu push/PR
                                  -a: filter archs (default: menu interaktif)
                                  -a all: upload semua biner lokal, tanpa menu
    -l,  --list [-v] [pkg...]  status build lokal: binary vs template
                                  -v: detail per arch
    -r,  --rollback <pkg> [version] [-y]
                                rollback ke version_revision stabil sebelumnya
    --yank <pkg>:<ver_rev>[@arch]
                              hapus versi spesifik dari release (tanpa ubah template)
    search <query>            cari template (nama atau deskripsi) + info detail
    -h,  --help

  Host: $HOST_ARCH
  Tag : ${ALL[*]}
EOF
}

case "${1:-}" in
    -s|--setup)       cmd_setup ;;
    -pc|--prep-cross) cmd_prep_cross ;;
    -dr|--doctor)     cmd_doctor ;;
    -sy|--sync)       cmd_sync ;;
    -U|--update)      cmd_update ;;
    -b|--build)       shift; cmd_build "$@" ;;
    -f|--force)       shift; cmd_force "$@" ;;
    -c|--clean)       cmd_clean ;;
    -z|--zap)         shift; cmd_zap "$@" ;;
    -rm|--remove)     shift; cmd_remove "$@" ;;
    -u|--upload)      shift; cmd_upload "$@" ;;
    -l|--list)        shift; cmd_list "$@" ;;
    -r|--rollback)    shift; cmd_rollback "$@" ;;
    --yank)           shift; cmd_yank "$@" ;;
    search)           shift; cmd_search "$@" ;;
    -h|--help|"")     usage ;;
    *) err "opsi tidak dikenal: $1"; usage; exit 1 ;;
esac