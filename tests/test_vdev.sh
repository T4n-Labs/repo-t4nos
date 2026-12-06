#!/usr/bin/env bash
# Suite: vdev/ (tools.sh + src/*.sh) dan setup.sh. gh / xbps-* dipalsukan lewat PATH;
# xbps-src palsu; void-packages = repo git sementara. Tidak ada jaringan, tidak ada root,
# tidak ada penulisan di luar $TMP. setup.sh hanya dijalankan dengan CONF_FILE di $TMP.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/lib.sh
. "$HERE/lib.sh"
t4n_init vdev
cd "$T4N_REPO" || exit 2

ALL_TAGS=(x86_64 x86_64-musl aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl i686)

# ───────── stub ─────────
STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/gh"
cat > "$STUB/gh" <<'GH'
#!/usr/bin/env bash
log="${GH_LOG:-/dev/null}"
printf '%s\n' "$*" >> "$log"
H="${GH_H:-}"
case "${GH_MODE:-}" in
  noauth)  [ "$1" = auth ] && exit 1 ;;
  apifail) [ "$1" = api ] && { echo "HTTP 404 Not Found" >&2; exit 1; } ;;
  nowrite) [ "$1" = api ] && { echo false; exit 0; } ;;
esac
case "$1" in
  auth) exit 0 ;;
  api)  echo true ;;
  release)
    case "$2" in
      view)
        tag="$3"; f="$H/assets.$tag"
        if [ -f "$f" ]; then
          case " $* " in
            *" --json "*) cat "$f" ;;
            *)            echo '{"assets":[]}' ;;
          esac
          exit 0
        fi
        exit "${GH_VIEW_RC:-1}" ;;
      create)       shift 2; echo "CREATE $*" >> "$log" ;;
      upload)       shift 2; echo "UPLOAD $*" >> "$log" ;;
      delete-asset) echo "DELETE $3 $4" >> "$log" ;;
    esac ;;
  workflow) echo "WORKFLOW $*" >> "$log" ;;
  run)      exit 0 ;;
  pr)       echo "PR $*" >> "$log" ;;
esac
exit 0
GH
cat > "$STUB/xbps-uhelper" <<'UH'
#!/usr/bin/env python3
import re, sys
cmd = sys.argv[1]
if cmd == "getpkgname":
    print(re.sub(r"-[^-]*$", "", sys.argv[2]))
elif cmd == "arch":
    print("x86_64")
elif cmd == "cmpver":
    def key(v):
        rev = 1
        base = v
        m = re.match(r"^(.*)_(\d+)$", v)
        if m:
            base, rev = m.group(1), int(m.group(2))
        parts = []
        for p in re.split(r"[.]", base):
            parts.append((0, int(p)) if p.isdigit() else (1, p))
        return (parts, rev)
    a, b = key(sys.argv[2]), key(sys.argv[3])
    sys.exit(1 if a > b else (255 if a < b else 0))
UH
cat > "$STUB/xbps-query" <<'XQ'
#!/usr/bin/env bash
exit 0
XQ
chmod +x "$STUB"/*
export PATH="$STUB:$PATH" GH_LOG="$TMP/gh.log" GH_H="$TMP/gh" XSRC_LOG="$TMP/xsrc.log"

mk_gh_assets() { # <tag> <asset...>
  local tag="$1"; shift
  : > "$GH_H/assets.$tag"
  local a
  for a in "$@"; do printf '%s\n' "$a" >> "$GH_H/assets.$tag"; done
}
write_xsrc() { # <void-packages-dir>
  cat > "$1/xbps-src" <<'XS'
#!/usr/bin/env bash
echo "XBPS-SRC $*" >> "${XSRC_LOG:-/dev/null}"
if [ -n "${XSRC_FAIL:-}" ]; then
  case " $* " in *" $XSRC_FAIL "*) exit 1 ;; esac
fi
if [ "$1" = "-A" ] && [ "${3:-}" = "binary-bootstrap" ]; then
  d="$(cd "$(dirname "$0")" && pwd)/masterdir-$2/usr/bin"
  mkdir -p "$d"; : > "$d/xbps-uhelper"; chmod +x "$d/xbps-uhelper"
fi
exit 0
XS
  chmod +x "$1/xbps-src"
}
mk_vp() { # <dir> → void-packages PALSU yang sudah lengkap/siap
  local vp="$1" a
  mkdir -p "$vp/.git" "$vp/srcpkgs" "$vp/etc" "$vp/hostdir/binpkgs"
  echo "XBPS_ALLOW_RESTRICTED=yes" > "$vp/etc/conf"
  write_xsrc "$vp"
  for a in "${ALL_TAGS[@]}"; do
    mkdir -p "$vp/masterdir-$a/usr/bin"
    : > "$vp/masterdir-$a/usr/bin/xbps-uhelper"
    chmod +x "$vp/masterdir-$a/usr/bin/xbps-uhelper"
  done
}
mk_vp_blank() { # <dir> → clone baru, belum di-bootstrap
  mkdir -p "$1/.git" "$1/srcpkgs" "$1/etc"
  write_xsrc "$1"
}
mk_tpl() { # <dir-template> <nama> [baris tambahan...]
  local d="$1/$2"; mkdir -p "$d"; local n="$2"; shift 2
  {
    printf 'pkgname=%s\nversion=%s\nrevision=%s\nshort_desc="test %s"\n' "$n" "${V:-1.0}" "${REV:-1}" "$n"
    [ $# -gt 0 ] && printf '%s\n' "$@"
  } > "$d/template"
}
count_lines() { if [ -s "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }

# ═════════════════════════════════════════════════════════════════
section "guard nama: name_safe (charset, Invarian 6) vs pkg_safe (path-safe)"
for good in tpkg 'x+y_z.1' a-b A1 'lib++' 'gtk+3'; do
  check "name_safe menerima '$good'" vdev_bash 'name_safe "$1"' "$good"
  check "pkg_safe menerima '$good'"  vdev_bash 'pkg_safe "$1"' "$good"
done
for bad in '' ' ' 'a b' 'a/b' 'a;b' 'a$b' 'tpkg~1' "a'b" 'ä' 'a:b'; do
  refuse "name_safe menolak '$bad'" vdev_bash 'name_safe "$1"' "$bad"
  refuse "pkg_safe  menolak '$bad'" vdev_bash 'pkg_safe "$1"' "$bad"
done
for tricky in . .. -x -rf .hidden; do
  check  "name_safe (hanya charset) menerima '$tricky'" vdev_bash 'name_safe "$1"' "$tricky"
  refuse "pkg_safe menolak '$tricky'" vdev_bash 'pkg_safe "$1"' "$tricky"
done

# ═════════════════════════════════════════════════════════════════
section "flags_for — tabel terdokumentasi (DEV §6), per host"
exp_x86_64='x86_64:|x86_64-musl:-A x86_64-musl|i686:-A i686|aarch64:-a aarch64|aarch64-musl:-A x86_64-musl -a aarch64-musl|armv6l:-a armv6l|armv6l-musl:-A x86_64-musl -a armv6l-musl|armv7l:-a armv7l|armv7l-musl:-A x86_64-musl -a armv7l-musl'
exp_musl='x86_64:-A x86_64|x86_64-musl:|aarch64:-A x86_64 -a aarch64|aarch64-musl:-a aarch64-musl|armv6l:-A x86_64 -a armv6l|armv6l-musl:-a armv6l-musl|armv7l:-A x86_64 -a armv7l|armv7l-musl:-a armv7l-musl'
exp_aarch64='aarch64:|aarch64-musl:-A aarch64-musl|armv7l:-a armv7l|armv7l-musl:-A aarch64-musl -a armv7l-musl'
for host in x86_64 x86_64-musl aarch64; do
  case "$host" in x86_64) exp="$exp_x86_64";; x86_64-musl) exp="$exp_musl";; aarch64) exp="$exp_aarch64";; esac
  IFS='|' read -ra pairs <<< "$exp"
  for pr in "${pairs[@]}"; do
    tgt="${pr%%:*}"; want="${pr#*:}"
    got=$(T_HOST=$host vdev_bash 'flags_for "$1" | xargs' "$tgt")
    eq "host $host → $tgt" "$want" "$got"
  done
done
refuse "flags_for menolak arsitektur tak dikenal (i686-musl)" vdev_bash 'flags_for i686-musl'

# ═════════════════════════════════════════════════════════════════
section "menu: input berawalan nol ('08'/'09') dibaca desimal, bukan oktal"
TP="$TMP/tpl-menu"; mk_tpl "$TP" t1; mk_tpl "$TP" t2
out=$(printf '08 09 1\n' | T_TPL="$TP" vdev_bash 'set -euo pipefail; menu_arch t1' 2>/dev/null | xargs)
eq "menu_arch '08 09 1' → armv7l-musl i686 x86_64" "armv7l-musl i686 x86_64" "$out"
out=$(printf '10\n' | T_TPL="$TP" vdev_bash 'menu_arch t1' 2>/dev/null | xargs)
eq "menu_arch '10' (= semua) → 9 arsitektur" "9" "$(echo "$out" | wc -w | tr -d ' ')"
out=$(printf '010\n' | T_TPL="$TP" vdev_bash 'menu_arch t1' 2>/dev/null | xargs)
eq "menu_arch '010' juga = semua" "9" "$(echo "$out" | wc -w | tr -d ' ')"
out=$(printf 'all\n' | T_TPL="$TP" vdev_bash 'menu_arch t1' 2>/dev/null | xargs)
eq "menu_arch 'all' → 9 arsitektur" "9" "$(echo "$out" | wc -w | tr -d ' ')"
err=$(printf '08 02\n' | T_TPL="$TP" vdev_bash 'set -euo pipefail; menu_pkg' 2>&1 >/dev/null | strip_ansi)
lacks "menu_pkg '08' tanpa error aritmetika" "$err" "value too great"
out=$(printf '08 02\n' | T_TPL="$TP" vdev_bash 'menu_pkg' 2>/dev/null | xargs)
eq "menu_pkg: '08' di luar rentang diabaikan, '02' → t2" "t2" "$out"
out=$(printf '2 1 t1\n' | T_TPL="$TP" vdev_bash 'menu_pkg' 2>/dev/null | xargs)
has "menu_pkg menerima nomor dan nama" "$out" "t2"
out=$(printf '../x t2\n' | T_TPL="$TP" vdev_bash 'menu_pkg' 2>/dev/null | xargs)
eq "menu_pkg menolak nama tak aman ('../x'), menerima 't2'" "t2" "$out"

# ═════════════════════════════════════════════════════════════════
section "tpl_stage + manifest (.git/t4n-staged)"
TP="$TMP/tpl-stage"; VPD="$TMP/vp-stage"; mk_tpl "$TP" ok; mk_vp "$VPD"
mkdir -p "$VPD/srcpkgs/official"; echo official > "$VPD/srcpkgs/official/template"
for bad in '../../vp-stage/srcpkgs/official' '..' '.' '-x' '.hidden' 'a/b' ''; do
  T_TPL="$TP" T_VP="$VPD" vdev_bash 'tpl_stage "$1"' "$bad" >/dev/null 2>&1; rc=$?
  if [ $rc -ne 0 ] && [ -f "$VPD/srcpkgs/official/template" ]; then
    pass "tpl_stage menolak '$bad' (rc=$rc), srcpkgs utuh"
  else
    fail "tpl_stage '$bad'" "rc=$rc"
  fi
done
refuse "tpl_stage menolak template yang tidak ada" \
  env T_TPL="$TP" T_VP="$VPD" bash -c "$(t4n_src)"'tpl_stage nope'
T_TPL="$TP" T_VP="$VPD" vdev_bash 'tpl_stage ok' >/dev/null 2>&1
check "tpl_stage 'ok' menyalin template" test -f "$VPD/srcpkgs/ok/template"
eq "manifest memuat 'ok'" "ok" "$(cat "$VPD/.git/t4n-staged")"
T_TPL="$TP" T_VP="$VPD" vdev_bash 'tpl_stage ok' >/dev/null 2>&1
eq "manifest tidak menggandakan entri" "1" "$(count_lines "$VPD/.git/t4n-staged")"

# ═════════════════════════════════════════════════════════════════
section "cmd_build: validasi SEBELUM ensure_env (clone/bootstrap)"
TP="$TMP/tpl-b1"; VPD="$TMP/vp-b1"; mk_tpl "$TP" good; mk_vp "$VPD"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'ensure_env(){ echo SETUP_DIPANGGIL; }; cmd_build paket-typo -a x86_64' 2>&1 | strip_ansi)
lacks "typo nama → ensure_env TIDAK dipanggil" "$out" "SETUP_DIPANGGIL"
has   "typo nama → pesan 'template tidak ada'" "$out" "template tidak ada"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'ensure_env(){ echo SETUP_DIPANGGIL; }; cmd_build good ../x -a x86_64' 2>&1 | strip_ansi)
lacks "satu nama tak aman di antara yang valid → ensure_env tidak dipanggil" "$out" "SETUP_DIPANGGIL"
has   "pesan 'tidak aman'" "$out" "tidak aman"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'ensure_env(){ echo SETUP_DIPANGGIL; }; cmd_build good -a x86_64' 2>&1 | strip_ansi)
has "nama valid → ensure_env dipanggil" "$out" "SETUP_DIPANGGIL"

section "cmd_build: integrasi dengan xbps-src palsu (clean lalu build)"
TP="$TMP/tpl-b2"; VPD="$TMP/vp-b2"; mk_vp "$VPD"
mk_tpl "$TP" t1; mk_tpl "$TP" t2 'archs=noarch'; mk_tpl "$TP" t3 'archs=x86_64'
run_build() {
  : > "$XSRC_LOG"
  export XSRC_FAIL="${XSRC_FAIL:-}"
  T_TPL="$TP" T_VP="$VPD" vdev_bash \
    'qemu_available_for(){ return 0; }; cmd_build "$@"' "$@" 2>&1 | strip_ansi
  return "${PIPESTATUS[0]}"
}
pkglog() { grep -E '^XBPS-SRC( .*)? pkg ' "$XSRC_LOG" || true; }

out=$(run_build t1 -a x86_64 aarch64); rc=$?
eq "t1 -a x86_64 aarch64 → rc 0" 0 "$rc"
eq "xbps-src: native lalu cross" $'XBPS-SRC pkg t1\nXBPS-SRC -a aarch64 pkg t1' "$(pkglog)"
has "cache dibersihkan sebelum build native" "$(cat "$XSRC_LOG")" "XBPS-SRC clean t1"
has "cache dibersihkan sebelum build cross" "$(cat "$XSRC_LOG")" "XBPS-SRC -a aarch64 clean t1"
check "template di-stage ke srcpkgs/t1" test -f "$VPD/srcpkgs/t1/template"
run_build t1 -a all >/dev/null
eq "-a all → 9 build" 9 "$(grep -c ' pkg t1$' "$XSRC_LOG")"
run_build t1 -a 'x86_64*' >/dev/null
eq "-a 'x86_64*' → glibc + musl" $'XBPS-SRC pkg t1\nXBPS-SRC -A x86_64-musl pkg t1' "$(pkglog)"
run_build t2 -a x86_64 aarch64 i686 >/dev/null
eq "archs=noarch → SATU build untuk banyak target" $'XBPS-SRC pkg t2' "$(pkglog)"
out=$(run_build t3 -a aarch64); rc=$?
eq "arsitektur di luar archs → tidak ada build" 0 "$(grep -c ' pkg t3$' "$XSRC_LOG")"
has "…dengan pesan 'tidak ada irisan arch'" "$out" "tidak ada irisan arch"
eq "…dan rc 0" 0 "$rc"
out=$(XSRC_FAIL=aarch64 run_build t1 -a x86_64 aarch64 i686); rc=$?
eq "satu arsitektur gagal → rc 1" 1 "$rc"
eq "…tetapi arsitektur lain tetap dibangun (3 percobaan)" 3 "$(grep -c ' pkg t1$' "$XSRC_LOG")"
has "…dan ringkasan melaporkan kegagalan" "$out" "aarch64"
out=$(XSRC_FAIL=aarch64 T_TPL="$TP" T_VP="$VPD" vdev_bash \
  'set -euo pipefail; qemu_available_for(){ return 0; }; cmd_build t1 -a x86_64 aarch64' 2>&1); rc=$?
eq "di bawah set -euo pipefail: build gagal tetap rc 1" 1 "$rc"

# ═════════════════════════════════════════════════════════════════
section "cmd_sync: salin, perbarui, pulihkan upstream, bersihkan (repo git sungguhan)"
TP="$TMP/tpl-sync"; VPD="$TMP/vp-sync"; mkdir -p "$VPD/srcpkgs/official" "$VPD/srcpkgs/keep" "$TP"
( cd "$VPD" && git init -q . && echo upstream > srcpkgs/official/template && echo k > srcpkgs/keep/template \
  && git add -A && git -c user.email=t@t -c user.name=t commit -qm init )
mk_tpl "$TP" new1; mk_tpl "$TP" official 'short_desc="overlay"'
mkdir -p "$TP/bad name"; echo 'pkgname=bad' > "$TP/bad name/template"
sync() { T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_sync' 2>&1 | strip_ansi; }
out=$(sync)
check "template baru disalin"                 test -f "$VPD/srcpkgs/new1/template"
check "overlay menimpa nama yang ada di upstream" grep -q overlay "$VPD/srcpkgs/official/template"
check "nama tidak aman dilewati"              test ! -e "$VPD/srcpkgs/bad name"
has   "…dengan peringatan"                     "$out" "tidak aman"
eq "manifest berisi new1 + official" $'new1\nofficial' "$(sort "$VPD/.git/t4n-staged")"
out=$(sync); has "sync kedua: tidak ada yang berubah (0 template)" "$out" "0 template disinkronkan"
echo 'extra=1' >> "$TP/new1/template"; out=$(sync)
check "template berubah → disalin ulang" grep -q 'extra=1' "$VPD/srcpkgs/new1/template"
rm -rf "$TP/official"; out=$(sync)
eq "official dihapus dari pkg-template → resep UPSTREAM dipulihkan" "upstream" "$(cat "$VPD/srcpkgs/official/template")"
has "…dengan pesan pemulihan" "$out" "dipulihkan"
rm -rf "$TP/new1"; out=$(sync)
check "new1 (bukan upstream) dibersihkan dari srcpkgs" test ! -e "$VPD/srcpkgs/new1"
eq "manifest kosong setelah semua dibersihkan" "0" "$(count_lines "$VPD/.git/t4n-staged")"
check "resep upstream lain tidak tersentuh" grep -qx k "$VPD/srcpkgs/keep/template"
mkdir -p "$VPD/srcpkgs/victim"; echo v > "$VPD/srcpkgs/victim/template"
printf '../victim\n..\n' > "$VPD/.git/t4n-staged"; sync >/dev/null
check "manifest yang dirusak tidak bisa memicu penghapusan di luar nama aman" test -f "$VPD/srcpkgs/victim/template"

# ═════════════════════════════════════════════════════════════════
section "route_tags di bawah set -e"
out=$(vdev_bash 'set -euo pipefail; tags=$(route_tags x.aarch64.xbps aarch64 "x86_64 i686") || tags=""; if [ -z "$tags" ]; then echo LANJUT_KE_WARN; fi; tags=$(route_tags x.noarch.xbps noarch "x86_64 i686"); echo "noarch=$(echo $tags)"; tags=$(route_tags x.i686.xbps i686 "x86_64 i686"); echo "i686=$tags"')
has "arch di luar archs → skrip lanjut (bukan mati)" "$out" "LANJUT_KE_WARN"
has "noarch → fanout ke semua tag yang didukung"     "$out" "noarch=x86_64 i686"
has "arch tepat → satu tag"                           "$out" "i686=i686"
eq  "route_tags selalu return 0" "0" "$(vdev_bash 'route_tags x aarch64 "x86_64" >/dev/null; echo $?')"

# ═════════════════════════════════════════════════════════════════
section "cmd_upload: gh belum login ≠ API gagal ≠ tanpa izin push"
for m in noauth apifail nowrite ok; do
  out=$(GH_MODE=$m vdev_bash 'cmd_upload tpkg < /dev/null; echo "rc=$?"' 2>&1 | strip_ansi)
  case $m in
    noauth)  has "noauth → pesan 'belum terautentikasi'" "$out" "belum terautentikasi"; has "noauth → rc=1" "$out" "rc=1"
             lacks "noauth → bukan pesan izin" "$out" "akses write" ;;
    apifail) has "apifail → 'gagal memeriksa izin'" "$out" "gagal memeriksa izin"; has "apifail → rc=1" "$out" "rc=1"
             lacks "apifail → tidak dianggap tanpa izin" "$out" "Tidak punya akses write"; has "apifail → pesan API disertakan" "$out" "404" ;;
    nowrite) has "nowrite → 'Tidak punya akses write'" "$out" "Tidak punya akses write"; has "nowrite → rc=0" "$out" "rc=0"
             lacks "nowrite → bukan pesan auth" "$out" "belum terautentikasi" ;;
  esac
done

section "cmd_upload: routing, --clobber, trigger sekali, tanpa .sig2 (Invarian 8)"
TP="$TMP/tpl-up"; VPD="$TMP/vp-up"; mk_vp "$VPD"; BP="$VPD/hostdir/binpkgs"
mk_tpl "$TP" t1 'subpackages="${pkgname}-devel"' 'archs="x86_64* aarch64*"'; mk_tpl "$TP" t2 'archs=noarch'
for f in t1-1.0_1.x86_64.xbps t1-1.0_1.aarch64-musl.xbps t1-devel-1.0_1.x86_64.xbps t1-0.9_1.x86_64.xbps \
         other-1.0_1.x86_64.xbps t1-1.0_1.i686.xbps 't1-1.0_1.x86_64~x.xbps' t2-1.0_1.noarch.xbps; do : > "$BP/$f"; done
: > "$BP/t1-1.0_1.x86_64.xbps.sig2"
: > "$GH_LOG"; rm -f "$GH_H"/assets.*
out=$(GH_VIEW_RC=1 T4N_UPLOAD_VERSION=1.0_1 T_TPL="$TP" T_VP="$VPD" \
  vdev_bash 'cmd_upload t1 t2 < /dev/null; echo "rc=$?"' 2>&1 | strip_ansi)
has "rc=0" "$out" "rc=0"
ups=$(grep '^UPLOAD ' "$GH_LOG")
has   "t1 x86_64 → tag x86_64"                 "$ups" "UPLOAD x86_64 $BP/t1-1.0_1.x86_64.xbps"
has   "t1 aarch64-musl → tag aarch64-musl"     "$ups" "UPLOAD aarch64-musl $BP/t1-1.0_1.aarch64-musl.xbps"
has   "subpackage t1-devel ikut"               "$ups" "t1-devel-1.0_1.x86_64.xbps"
lacks "versi lain (0.9_1) dilewati"            "$ups" "t1-0.9_1"
lacks "paket lain dilewati"                    "$ups" "other-1.0_1"
lacks "arch di luar archs (i686) dilewati"     "$ups" "t1-1.0_1.i686"
lacks "nama tak aman dilewati"                 "$ups" "x86_64~x"
lacks ".sig2 TIDAK pernah diunggah"            "$ups" "sig2"
eq    "semua upload memakai --clobber" "$(grep -c -- '--clobber' <<<"$ups")" "$(grep -c '' <<<"$ups")"
eq    "noarch → fanout ke 9 tag" 9 "$(grep -c '^UPLOAD .*t2-1.0_1.noarch.xbps' <<<"$ups")"
has   "release dibuat bila belum ada (--prerelease)" "$(grep '^CREATE ' "$GH_LOG" | head -1)" "--prerelease"
eq    "workflow di-trigger TEPAT sekali" 1 "$(grep -c '^WORKFLOW ' "$GH_LOG")"
has   "…memuat daftar tag yang tersentuh" "$(grep '^WORKFLOW ' "$GH_LOG")" "process.yml -R T4n-Labs/repo-t4nos -f tags="
has   "…termasuk x86_64 dan aarch64-musl" "$(grep '^WORKFLOW ' "$GH_LOG")" "aarch64-musl"
out=$(T4N_UPLOAD_VERSION=1.0_1 T_TPL="$TP" T_VP="$TMP/vp-kosong" vdev_bash \
  'mkdir -p "$VP/hostdir/binpkgs"; : > "$GH_LOG"; cmd_upload t1 < /dev/null' 2>&1 | strip_ansi)
has "tanpa biner → peringatan 'tidak ada biner cocok'" "$out" "tidak ada biner cocok"
eq  "…dan tanpa trigger workflow" 0 "$(grep -c '^WORKFLOW ' "$GH_LOG")"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_upload ../x < /dev/null' 2>&1 | strip_ansi)
has "nama tak aman di -u → dilewati dengan peringatan" "$out" "tidak aman"

section "menu_upload_version: pemilihan versi jika ada >1 biner"
TP="$TMP/tpl-mv"; VPD="$TMP/vp-mv"; mk_vp "$VPD"; BP="$VPD/hostdir/binpkgs"
mk_tpl "$TP" tpkg 'archs=x86_64'
mk_gh_assets x86_64 tpkg-1.1.0_2.x86_64.xbps
touch "$BP/tpkg-1.1.0_1.x86_64.xbps" "$BP/tpkg-1.1.0_2.x86_64.xbps"
: > "$GH_LOG"
out=$(printf '1\nn\n' | T4N_UPLOAD_VERSION= T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_upload tpkg' 2>&1 | strip_ansi)
has "version picker: menampilkan opsi 1.1.0_1" "$out" "1.1.0_1"
has "version picker: menampilkan opsi 1.1.0_2" "$out" "1.1.0_2"
has "version picker: upload hanya versi 1.1.0_1" "$(cat "$GH_LOG")" "UPLOAD x86_64 $BP/tpkg-1.1.0_1.x86_64.xbps"
lacks "version picker: tidak upload versi 1.1.0_2" "$(cat "$GH_LOG")" "tpkg-1.1.0_2.x86_64.xbps"

section "cmd_yank: argumen spec, interaktif, dan konfirmasi"
TP="$TMP/tpl-yank"; VPD="$TMP/vp-yank"; mk_vp "$VPD"
mk_tpl "$TP" tpkg 'archs="x86_64*"'
mk_gh_assets x86_64 tpkg-1.1.0_2.x86_64.xbps
mk_gh_assets x86_64-musl tpkg-1.1.0_2.x86_64-musl.xbps

# Test 1: spec eksplisit + -y
: > "$GH_LOG"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_yank "tpkg:1.1.0_2@x86_64" -y < /dev/null' 2>&1 | strip_ansi)
has "yank argumen: trigger CI" "$(cat "$GH_LOG")" "WORKFLOW workflow run process.yml"
has "yank argumen: tag x86_64" "$(cat "$GH_LOG")" "tags=x86_64"
has "yank argumen: spec yg tepat" "$(cat "$GH_LOG")" "yank=tpkg:1.1.0_2@x86_64"

# Test 2: interaktif, dibatalkan
: > "$GH_LOG"
out=$(printf 'tpkg\n1\n1\nn\n' | T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_yank' 2>&1 | strip_ansi)
has "yank interaktif: prompt 'Versi di release'" "$out" "Versi di release"
has "yank interaktif: menampilkan versi 1.1.0_2" "$out" "1.1.0_2"
has "yank interaktif: dibatalkan (jawab n)" "$out" "dibatalkan"
eq  "yank interaktif: CI TIDAK ter-trigger" 0 "$(grep -c '^WORKFLOW ' "$GH_LOG")"

# Test 3: interaktif, dikonfirmasi
: > "$GH_LOG"
out=$(printf 'tpkg\n1\n1\ny\n' | T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_yank' 2>&1 | strip_ansi)
has "yank interaktif: trigger CI" "$(cat "$GH_LOG")" "WORKFLOW workflow run process.yml"
has "yank interaktif: tag x86_64" "$(cat "$GH_LOG")" "tags=x86_64"

section "cmd_rollback: build jika perlu, upload target, lalu trigger CI yank"
TP="$TMP/tpl-rb"; VPD="$TMP/vp-rb"; mk_vp "$VPD"
mk_tpl "$TP" tpkg 'archs=x86_64'
mk_gh_assets x86_64 tpkg-1.1.0_2.x86_64.xbps
: > "$GH_LOG"
out=$(printf '\n\n' | T_TPL="$TP" T_VP="$VPD" vdev_bash '
  _build_impl(){ echo BUILD_CALLED; mkdir -p "$VP/hostdir/binpkgs"
    : > "$VP/hostdir/binpkgs/tpkg-1.0_1.x86_64.xbps"; return 0; }
  cmd_rollback tpkg 1.0_1 -y' 2>&1 | strip_ansi)
has "rollback: step 1/3 build" "$out" "STEP 1/3: build"
has "rollback: _build_impl dipanggil" "$out" "BUILD_CALLED"
has "rollback: step 2/3 upload" "$out" "STEP 2/3: upload"
has "rollback: step 3/3 trigger CI yank" "$out" "STEP 3/3: trigger CI yank"
has "rollback: upload target ke tag x86_64" "$(cat "$GH_LOG")" "UPLOAD x86_64 $VPD/hostdir/binpkgs/tpkg-1.0_1.x86_64.xbps"
has "rollback: yank spec ke x86_64" "$(cat "$GH_LOG")" "yank=tpkg:1.1.0_2@x86_64"
eq "rollback: template diubah ke target" "version=1.0" "$(grep '^version=' "$TP/tpkg/template")"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_rollback tpkg 9.9_9 -y' </dev/null 2>&1); rc=$?
out=$(printf '%s\n' "$out" | strip_ansi)
has "rollback menolak target > current (UPGRADE)" "$out" "UPGRADE"
eq  "…rc=1" 1 "$rc"

# ═════════════════════════════════════════════════════════════════
section "git_offer: aman tanpa TTY, selalu return 0"
out=$(vdev_bash 'set -euo pipefail; git_offer; echo SELESAI_NORMAL' < /dev/null 2>&1 | strip_ansi)
has "stdin kosong (EOF) → lanjut normal" "$out" "SELESAI_NORMAL"
stubgit='git(){ echo "[git $*]"; if [ "$3" = remote ]; then echo "$ORIGIN"; fi; }; gh(){ echo "[gh $*]"; }; REPO_DIR=/nonexistent; '
out=$(printf 'y\nn\n' | ORIGIN=git@github.com:fork/repo-t4nos.git vdev_bash "${stubgit}"'set -euo pipefail; git_offer; echo "rc=$?"' 2>&1 | strip_ansi)
has   "jawab y lalu n → git push dijalankan" "$out" "[git -C /nonexistent push]"
lacks "…PR tidak dibuat"                     "$out" "gh pr create"
has   "…rc=0 setelah menolak PR"             "$out" "rc=0"
out=$(printf 'y\ny\n' | ORIGIN=git@github.com:fork/repo-t4nos.git vdev_bash "${stubgit}"'git_offer' 2>&1 | strip_ansi)
has "origin fork + y/y → gh pr create ke upstream" "$out" "[gh pr create --repo T4n-Labs/repo-t4nos --fill]"
out=$(printf 'y\ny\n' | ORIGIN=git@github.com:T4n-Labs/repo-t4nos.git vdev_bash "${stubgit}"'git_offer' 2>&1 | strip_ansi)
lacks "origin = repo resmi → tidak menawarkan PR" "$out" "gh pr create"
out=$(printf 'n\n' | vdev_bash "${stubgit}"'git_offer' 2>&1 | strip_ansi)
lacks "jawab n → tidak push" "$out" "push"
out=$(printf 'y\n\n' | ORIGIN=git@github.com:fork/repo-t4nos.git vdev_bash "${stubgit}"'git(){ if [ "$3" = push ]; then return 1; fi; echo "$ORIGIN"; }; git_offer; echo "rc=$?"' 2>&1 | strip_ansi)
has "push gagal → hanya peringatan, rc=0" "$out" "rc=0"

# ═════════════════════════════════════════════════════════════════
section "modul vdev/src: di-source tanpa side-effect; sumber kebenaran daftar tag"
cwd="$TMP/srcwd"; mkdir -p "$cwd"
for m in vdev/src/*.sh; do
  out=$(cd "$cwd" && bash -c ". \"$T4N_REPO/$m\"" 2>&1); rc=$?
  eq "source $m: rc=0 tanpa keluaran" "0|" "$rc|$out"
done
eq "tidak ada berkas dibuat saat source" "0" "$(ls -A "$cwd" | wc -l | tr -d ' ')"
eq "ALL = 9 tag berurutan" "x86_64 x86_64-musl aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl i686" "$(vdev_bash 'echo "${ALL[*]}"')"

# ═════════════════════════════════════════════════════════════════
section "tools.sh: dispatcher, symlink, search, perintah baru"
out=$(bash vdev/tools.sh -h 2>&1 | strip_ansi); rc=$?
has "-h memuat daftar tag" "$out" "Tag : x86_64 x86_64-musl"
has "-h memuat --rollback" "$out" "--rollback"
has "-h memuat --yank" "$out" "--yank"
eq  "-h rc 0" 0 "$rc"
out=$(bash vdev/tools.sh --bogus 2>&1 | strip_ansi)
has "opsi tak dikenal → pesan" "$out" "opsi tidak dikenal"
eq  "opsi tak dikenal → rc 1" 1 "$(bash vdev/tools.sh --bogus >/dev/null 2>&1; echo $?)"
ln -s "$T4N_REPO/vdev/tools.sh" "$TMP/tools"; ln -s "$TMP/tools" "$TMP/tools2"
out=$(bash "$TMP/tools" -h 2>&1 | strip_ansi); has "lewat symlink: modul src/ tetap ditemukan" "$out" "Tag : x86_64"
out=$(bash "$TMP/tools2" -h 2>&1 | strip_ansi); has "lewat symlink bertingkat" "$out" "Tag : x86_64"
out=$(bash vdev/tools.sh search tpkg 2>&1 | strip_ansi); rc=$?
has "search tpkg → ditemukan" "$out" "tpkg"; eq "search tpkg rc 0" 0 "$rc"
out=$(bash vdev/tools.sh search TPKG 2>&1 | strip_ansi); has "search tak peka huruf besar" "$out" "tpkg"
out=$(bash vdev/tools.sh search 'package manager' 2>&1 | strip_ansi); has "search juga mencari short_desc" "$out" "tpkg"
bash vdev/tools.sh search zzz-tidak-ada-xyz >/dev/null 2>&1; eq "search tanpa hasil → rc 1" 1 "$?"
out=$(bash vdev/tools.sh search 'zzz-tidak-ada-xyz' 2>&1 | strip_ansi); has "…dengan peringatan" "$out" "tidak ada template cocok"

# ═════════════════════════════════════════════════════════════════
section "setup.sh (sandbox: id/xbps-* palsu, CONF_FILE di \$TMP; tidak menyentuh /etc)"
SB="$TMP/setupbin"; mkdir -p "$SB"
printf '#!/bin/sh\necho "${T_UID:-0}"\n' > "$SB/id"
printf '#!/bin/sh\necho "${T_XARCH:-x86_64}"\n' > "$SB/xbps-uhelper"
printf '#!/bin/sh\necho "xbps-install $*" >> "$XI_LOG"\nexit "${XI_RC:-0}"\n' > "$SB/xbps-install"
chmod +x "$SB"/*
export XI_LOG="$TMP/xi.log"
setup() { # args… ; env var: T_UID T_XARCH XI_RC T4N_* CONF_FILE
  PATH="$SB:$PATH" CONF_FILE="${CONF_FILE:-$TMP/conf/10-t4nos.conf}" sh "$T4N_REPO/setup.sh" "$@" 2>&1
}
out=$(setup -h); rc=$?; has "-h menampilkan bantuan" "$out" "Pemakaian: sudo sh setup.sh"; eq "-h rc 0" 0 "$rc"
out=$(setup help); has "help = -h" "$out" "update [opsi]"
out=$(setup bogus); rc=$?; has "perintah tak dikenal → pesan" "$out" "Perintah tidak dikenal"
setup bogus >/dev/null; eq "perintah tak dikenal → rc 1" 1 "$?"
rm -f "$TMP/conf/10-t4nos.conf"; : > "$XI_LOG"
out=$(T_UID=1000 setup); rc=$?
has "non-root → minta sudo" "$out" "Jalankan dengan sudo"; eq "non-root rc 1" 1 "$rc"
check "non-root: konfigurasi TIDAK ditulis" test ! -e "$TMP/conf/10-t4nos.conf"
out=$(T_XARCH=x86_64-musl T4N_ASSUME_YES=1 setup); rc=$?
eq "ASSUME_YES rc 0" 0 "$rc"
eq "konfigurasi ditulis ke CONF_FILE (repository=BASE/arch)" "repository=https://repo.t4nlabs.web.id/x86_64-musl" "$(cat "$TMP/conf/10-t4nos.conf")"
has "arsitektur + libc terdeteksi" "$out" "x86_64-musl (musl)"
has "fingerprint resmi ditampilkan" "$out" "63:35:0c:65:0d:a5:f1:87:52:7e:c5:e9:13:3a:d6:2a"
eq  "ASSUME_YES → xbps-install -S -y" "xbps-install -S -y" "$(cat "$XI_LOG")"
: > "$XI_LOG"; CONF_FILE="$TMP/conf2/a.conf" T4N_BASE=https://mirror.example/rel T4N_ASSUME_YES=1 T_XARCH=aarch64 setup >/dev/null
eq "T4N_BASE + CONF_FILE dihormati (dan mkdir -p direktorinya)" "repository=https://mirror.example/rel/aarch64" "$(cat "$TMP/conf2/a.conf")"
echo "isi lama" > "$TMP/conf/10-t4nos.conf"; T4N_ASSUME_YES=1 setup >/dev/null
eq "setup menimpa konfigurasi lama" "repository=https://repo.t4nlabs.web.id/x86_64" "$(cat "$TMP/conf/10-t4nos.conf")"
rm -rf "$TMP/conf3"
out=$(CONF_FILE="$TMP/conf3/x.conf" T_XARCH=i686-musl T4N_ASSUME_YES=1 setup); rc=$?
has "i686-musl → 'belum disediakan'" "$out" "belum disediakan"; eq "i686-musl rc 1" 1 "$rc"
out=$(CONF_FILE="$TMP/conf3/x.conf" T_XARCH=riscv64 T4N_ASSUME_YES=1 setup)
has "arsitektur asing → 'tidak didukung'" "$out" "tidak didukung"
check "arsitektur tak didukung: konfigurasi tidak ditulis" test ! -e "$TMP/conf3/x.conf"
for a in x86_64 x86_64-musl aarch64 aarch64-musl armv6l armv6l-musl armv7l armv7l-musl i686; do
  rm -f "$TMP/conf3/x.conf"; CONF_FILE="$TMP/conf3/x.conf" T_XARCH=$a T4N_ASSUME_YES=1 setup >/dev/null
  eq "arsitektur $a diterima" "repository=https://repo.t4nlabs.web.id/$a" "$(cat "$TMP/conf3/x.conf" 2>/dev/null)"
done
if command -v setsid >/dev/null 2>&1; then
  : > "$XI_LOG"; out=$(PATH="$SB:$PATH" CONF_FILE="$TMP/conf4/x.conf" setsid -w sh "$T4N_REPO/setup.sh" 2>&1 < /dev/null); rc=$?
  has "tanpa TTY & tanpa ASSUME_YES → berhenti dengan petunjuk" "$out" "Tidak ada tty"; eq "…rc 1" 1 "$rc"
  eq  "…xbps-install tidak dipanggil" 0 "$(count_lines "$XI_LOG")"
else
  skip "tanpa TTY" "setsid tidak ada"
fi
rm -f "$TMP/conf/10-t4nos.conf"
out=$(setup update); rc=$?
has "update tanpa konfigurasi → 'belum dipasang'" "$out" "belum dipasang"; eq "…rc 1" 1 "$rc"
echo "repository=x" > "$TMP/conf/10-t4nos.conf"; : > "$XI_LOG"
out=$(setup update -y --foo < /dev/null); rc=$?
eq "update meneruskan opsi ke xbps-install -Su" "xbps-install -Su -y --foo" "$(cat "$XI_LOG")"; eq "update rc 0" 0 "$rc"
out=$(XI_RC=1 setup update < /dev/null); rc=$?
has "update gagal → petunjuk 'xbps-install -u xbps'" "$out" "xbps-install -u xbps"; eq "update gagal rc 1" 1 "$rc"
out=$(T_UID=1000 setup update); has "update non-root → minta sudo" "$out" "Jalankan dengan sudo"
NOX="$TMP/noxbps"; mkdir -p "$NOX"; printf '#!/bin/sh\necho 0\n' > "$NOX/id"; chmod +x "$NOX/id"
if ( PATH="/usr/bin:/bin" command -v xbps-uhelper >/dev/null 2>&1 ); then
  skip "tanpa xbps" "xbps-uhelper ada di sistem"
else
  out=$(PATH="$NOX:/usr/bin:/bin" CONF_FILE="$TMP/conf5/x" sh "$T4N_REPO/setup.sh" 2>&1)
  has "tanpa xbps → 'Void/T4n OS saja'" "$out" "Void/T4n OS saja"
fi

# ═════════════════════════════════════════════════════════════════
section "tpl_subpkgs: subpackage dari subpackages= DAN fungsi <nama>_package()"
T1="$TMP/sub1"; mkdir -p "$T1"
cat > "$T1/template" <<'TPLX'
pkgname=foo
subpackages="foo-doc ${pkgname}-x"
# comment_package() { bukan subpackage }
foo-devel_package() {
	short_desc+=" - development files"
}
  foo-libs_package ()   {
	:
}
bar() { :; }
TPLX
eq "subpackages= + *_package(), komentar & fungsi lain diabaikan" "foo-doc foo-x foo-devel foo-libs" "$(vdev_bash 'tpl_subpkgs "$1" foo | xargs' "$T1/template")"
eq "tanpa subpackage → kosong" "" "$(printf 'pkgname=x\n' > "$T1/t2"; vdev_bash 'tpl_subpkgs "$1" x | xargs' "$T1/t2")"
mkdir -p "$TMP/poison"; printf 'pkgname=p\nfoo_package() { touch %s/PWNED; }\n' "$TMP/poison" > "$TMP/poison/template"
vdev_bash 'tpl_subpkgs "$1" p >/dev/null' "$TMP/poison/template"; check "fungsi di template tidak pernah dieksekusi" test ! -e "$TMP/poison/PWNED"

# ═════════════════════════════════════════════════════════════════
section "cmd_setup: 9 masterdir, restricted, idempoten, kode keluar jujur"
VPD="$TMP/vp-setup"; mk_vp_blank "$VPD"
run_setup() {
  : > "$XSRC_LOG"
  T_VP="$VPD" vdev_bash '
    _ensure_qemu(){ return 1; }
    _bootstrap_needs_qemu(){ return 1; }
    _ensure_cross_toolchain(){ return 0; }
    cmd_setup' 2>&1 | strip_ansi
  return "${PIPESTATUS[0]}"
}
out=$(run_setup); rc=$?
eq "setup pertama rc 0" 0 "$rc"
eq "9 binary-bootstrap, urut ALL" "$(for a in "${ALL_TAGS[@]}"; do echo "XBPS-SRC -A $a binary-bootstrap"; done)" "$(cat "$XSRC_LOG")"
eq "XBPS_ALLOW_RESTRICTED=yes ditulis" "XBPS_ALLOW_RESTRICTED=yes" "$(cat "$VPD/etc/conf")"
out=$(run_setup); rc=$?
eq "setup kedua: tidak ada bootstrap ulang" 0 "$(count_lines "$XSRC_LOG")"
eq "…restricted tidak digandakan" 1 "$(grep -c XBPS_ALLOW_RESTRICTED "$VPD/etc/conf")"
has "…melaporkan 'sudah aktif'" "$out" "sudah aktif"
printf 'XBPS_CHROOT_CMD=uchroot' > "$VPD/etc/conf"
run_setup >/dev/null
eq "etc/conf tanpa newline akhir tidak dirusak" $'XBPS_CHROOT_CMD=uchroot\nXBPS_ALLOW_RESTRICTED=yes' "$(cat "$VPD/etc/conf")"
rm -rf "$VPD/masterdir-aarch64-musl" "$VPD/masterdir-i686"
out=$(XSRC_FAIL=aarch64-musl run_setup); rc=$?
eq "satu arsitektur gagal → rc 1 (jujur)" 1 "$rc"
has "…ringkasan menyebut arch gagal" "$out" "Arch gagal"
has "…jumlah gagal = 1" "$out" ": 1"
check "…arsitektur lain tetap dibuat (i686)" test -d "$VPD/masterdir-i686"

section "ensure_env: setup penuh TIDAK dipicu bila lingkungan siap"
VPD="$TMP/vp-env"; mk_vp "$VPD"
chk() { T_VP="$VPD" vdev_bash 'cmd_setup(){ echo SETUP_DIPANGGIL; }; ensure_env; echo "rc=$?"' 2>&1 | strip_ansi; }
out=$(chk); lacks "siap (git + masterdir host + restricted) → tanpa setup" "$out" "SETUP_DIPANGGIL"
rm "$VPD/etc/conf"; out=$(chk); has "restricted hilang → setup" "$out" "SETUP_DIPANGGIL"
echo "XBPS_ALLOW_RESTRICTED=yes" > "$VPD/etc/conf"
rm -rf "$VPD/masterdir-x86_64"; out=$(chk); has "masterdir host hilang → setup" "$out" "SETUP_DIPANGGIL"
mkdir -p "$VPD/masterdir-x86_64/usr/bin"; : > "$VPD/masterdir-x86_64/usr/bin/xbps-uhelper"; chmod +x "$VPD/masterdir-x86_64/usr/bin/xbps-uhelper"
out=$(T_VP="$VPD" vdev_bash 'cmd_setup(){ return 1; }; rm -rf "$VP/.git"; ensure_env; echo "rc=$?"' 2>&1 | strip_ansi)
has "setup gagal tidak menggagalkan build (rc=0)" "$out" "rc=0"
has "…tetapi memberi peringatan" "$out" "belum sempurna"

section "cmd_update / cmd_clean / cmd_zap"
VPD="$TMP/vp-upd"; mk_vp "$VPD"
for a in "${ALL_TAGS[@]}"; do
  case "$a" in x86_64|aarch64|i686) ;; *) rm -rf "$VPD/masterdir-$a" ;; esac
done
: > "$XSRC_LOG"; T_VP="$VPD" vdev_bash 'cmd_update' >/dev/null 2>&1; rc=$?
eq "update: tiap masterdir yang ADA (bukan hanya host)" $'XBPS-SRC -A x86_64 bootstrap-update\nXBPS-SRC -A aarch64 bootstrap-update\nXBPS-SRC -A i686 bootstrap-update' "$(cat "$XSRC_LOG")"
eq "update rc 0" 0 "$rc"
: > "$XSRC_LOG"; XSRC_FAIL=aarch64 T_VP="$VPD" vdev_bash 'cmd_update' >/dev/null 2>&1; rc=$?
eq "update: satu gagal → rc 1, yang lain tetap jalan" "1|3" "$rc|$(count_lines "$XSRC_LOG")"
mkdir -p "$TMP/vp-nomd/srcpkgs"; cp "$VPD/xbps-src" "$TMP/vp-nomd/xbps-src"
T_VP="$TMP/vp-nomd" vdev_bash 'cmd_update' >/dev/null 2>&1; eq "update tanpa masterdir → rc 1" 1 "$?"
T_VP="$TMP/tidak-ada" vdev_bash 'cmd_update' >/dev/null 2>&1; eq "update tanpa void-packages → rc 1" 1 "$?"

VPD="$TMP/vp-clean"; mk_vp "$VPD"
: > "$XSRC_LOG"; T_VP="$VPD" vdev_bash 'cmd_clean' >/dev/null 2>&1; rc=$?
eq "clean: default + semua masterdir (9)" 9 "$(count_lines "$XSRC_LOG")"
has "clean → xbps-src clean" "$(cat "$XSRC_LOG")" "XBPS-SRC clean"
eq "clean rc 0" 0 "$rc"
: > "$XSRC_LOG"; echo n | T_VP="$VPD" vdev_bash 'cmd_zap' >/dev/null 2>&1; rc=$?
eq "zap: jawab n → dibatalkan (rc 1), xbps-src TIDAK dipanggil" "1|0" "$rc|$(count_lines "$XSRC_LOG")"
T_VP="$VPD" vdev_bash 'cmd_zap' </dev/null >/dev/null 2>&1; rc=$?
eq "zap: stdin kosong (EOF) = tidak" "1|0" "$rc|$(count_lines "$XSRC_LOG")"
echo y | T_VP="$VPD" vdev_bash 'cmd_zap' >/dev/null 2>&1; rc=$?
eq "zap: jawab y → xbps-src zap (9 masterdir)" "0|9" "$rc|$(count_lines "$XSRC_LOG")"
has "…default zap dijalankan" "$(cat "$XSRC_LOG")" "XBPS-SRC zap"
: > "$XSRC_LOG"; T_VP="$VPD" vdev_bash 'cmd_zap -y' </dev/null >/dev/null 2>&1
eq "zap -y tanpa tanya" 9 "$(count_lines "$XSRC_LOG")"
XSRC_FAIL=zap T_VP="$VPD" vdev_bash 'cmd_zap -y' >/dev/null 2>&1; eq "zap gagal → rc 1" 1 "$?"
T_VP="$TMP/tidak-ada" vdev_bash 'cmd_zap -y' >/dev/null 2>&1; eq "zap tanpa void-packages → rc 1" 1 "$?"

section "cmd_force: -f, validasi sebelum ensure_env, satu implementasi dengan build"
TP="$TMP/tpl-f"; VPD="$TMP/vp-f"; mk_vp "$VPD"; mk_tpl "$TP" t1; mk_tpl "$TP" t2 'archs=noarch'
runf() {
  : > "$XSRC_LOG"
  export XSRC_FAIL="${XSRC_FAIL:-}"
  T_TPL="$TP" T_VP="$VPD" vdev_bash \
    'qemu_available_for(){ return 0; }; cmd_force "$@"' "$@" 2>&1 | strip_ansi
  return "${PIPESTATUS[0]}"
}
runf t1 -a x86_64 aarch64 >/dev/null
eq "force: -f di setiap build" $'XBPS-SRC -f pkg t1\nXBPS-SRC -f -a aarch64 pkg t1' "$(grep -E '^XBPS-SRC( .*)? pkg ' "$XSRC_LOG")"
runf t2 -a x86_64 i686 >/dev/null
eq "force + noarch → satu build" "XBPS-SRC -f pkg t2" "$(grep -E '^XBPS-SRC( .*)? pkg ' "$XSRC_LOG")"
out=$(runf t1 -a x86_64); has "pesan 'di-force'" "$out" "di-force"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'ensure_env(){ echo SETUP_DIPANGGIL; }; cmd_force paket-typo -a x86_64' 2>&1 | strip_ansi)
lacks "force: typo → ensure_env TIDAK dipanggil" "$out" "SETUP_DIPANGGIL"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_force ../x -a x86_64' 2>&1 | strip_ansi)
has "force: nama tak aman ditolak" "$out" "tidak aman"
out=$(XSRC_FAIL=aarch64 runf t1 -a x86_64 aarch64 i686); rc=$?
eq "force: satu gagal → rc 1, 3 percobaan" "1|3" "$rc|$(grep -c ' pkg t1$' "$XSRC_LOG")"

# ═════════════════════════════════════════════════════════════════
section "FIX.sh: hanya jalan bila dipercaya (sha256), env bersih, kegagalan men-skip paket"
TP="$TMP/tpl-fix"; VPD="$TMP/vp-fix"; mk_vp "$VPD"; mk_tpl "$TP" t9; mk_tpl "$TP" t1
cat > "$TP/t9/FIX.sh" <<'FX'
#!/bin/sh
echo "PKG=$T4N_PKG VER=$T4N_VERSION REV=$T4N_REVISION PHASE=$T4N_PHASE CWD=$(pwd) TOK=${GH_TOKEN:-none}${SIGN_KEY:-}" > "$T4N_VP/marker"
FX
runfix() {
  : > "$XSRC_LOG"
  export XSRC_FAIL="${XSRC_FAIL:-}"
  T_TPL="$TP" T_VP="$VPD" vdev_bash \
    'qemu_available_for(){ return 0; }; cmd_build "$@"' "$@" 2>&1 | strip_ansi
  return "${PIPESTATUS[0]}"
}
out=$(echo n | GH_TOKEN=rahasia runfix t9 -a x86_64); rc=$?
eq "belum dipercaya + jawab n → build di-skip (rc 1)" "1|0" "$rc|$(count_lines "$XSRC_LOG")"
check "…FIX.sh TIDAK dijalankan" test ! -e "$VPD/marker"
has "…pesan 'belum dipercaya' + petunjuk tinjau" "$out" "belum dipercaya"
out=$(runfix t9 -a x86_64 </dev/null); rc=$?
eq "stdin kosong (EOF) = tidak dipercaya" "1|0" "$rc|$(count_lines "$XSRC_LOG")"
out=$(echo y | GH_TOKEN=rahasia SIGN_KEY=kunci runfix t9 -a x86_64); rc=$?
eq "jawab y → FIX.sh jalan lalu build (rc 0)" "0|XBPS-SRC pkg t9" "$rc|$(grep -E '^XBPS-SRC( .*)? pkg t9$' "$XSRC_LOG")"
eq "FIX.sh menerima T4N_* dan CWD = srcpkgs/<pkg>, token TIDAK bocor" \
  "PKG=t9 VER=1.0 REV=1 PHASE=build CWD=$VPD/srcpkgs/t9 TOK=none" "$(cat "$VPD/marker")"
eq "hash tersimpan di .git/t4n-fix-trusted" "1" "$(grep -c ' t9$' "$VPD/.git/t4n-fix-trusted")"
rm "$VPD/marker"; out=$(runfix t9 -a x86_64 </dev/null); rc=$?
eq "run kedua: tanpa tanya, FIX.sh jalan lagi" "0|1" "$rc|$(test -f "$VPD/marker" && echo 1 || echo 0)"
echo '# diubah' >> "$TP/t9/FIX.sh"; rm "$VPD/marker"
out=$(runfix t9 -a x86_64 </dev/null); rc=$?
eq "isi FIX.sh berubah → dipercaya ulang (EOF → ditolak)" "1|0" "$rc|$(test -f "$VPD/marker" && echo 1 || echo 0)"
VPD2="$TMP/vp-fix2"; mk_vp "$VPD2"
: > "$XSRC_LOG"; T4N_TRUST_FIX=1 T_TPL="$TP" T_VP="$VPD2" vdev_bash \
  'qemu_available_for(){ return 0; }; cmd_build t9 -a x86_64' </dev/null >/dev/null 2>&1; rc=$?
eq "T4N_TRUST_FIX=1 → jalan tanpa tanya" "0|1" "$rc|$(test -f "$VPD2/marker" && echo 1 || echo 0)"
check "…dan tidak menyimpan kepercayaan" test ! -s "$VPD2/.git/t4n-fix-trusted"
printf '#!/bin/sh\nexit 3\n' > "$TP/t9/FIX.sh"
: > "$XSRC_LOG"; out=$(T4N_TRUST_FIX=1 T_TPL="$TP" T_VP="$VPD2" vdev_bash \
  'qemu_available_for(){ return 0; }; cmd_build t9 t1 -a x86_64' </dev/null 2>&1 | strip_ansi; exit "${PIPESTATUS[0]}"); rc=$?
eq "FIX.sh gagal → rc 1; paket itu di-skip, paket lain tetap dibangun" "1|XBPS-SRC pkg t1" "$rc|$(grep -E '^XBPS-SRC( .*)? pkg ' "$XSRC_LOG")"
has "…pesan 'FIX: t9 gagal (exit 3)'" "$out" "gagal (exit 3)"

section "cmd_sync + FIX.sh: pulihkan common/shlibs, cadangkan edit manual, terapkan ulang"
TP="$TMP/tpl-fs"; VPD="$TMP/vp-fs"; mkdir -p "$VPD/common" "$VPD/srcpkgs" "$TP"
( cd "$VPD" && git init -q . && printf 'libc.so.6 glibc-2.0_1\n' > common/shlibs && git add -A \
  && git -c user.email=t@t -c user.name=t commit -qm init )
mk_tpl "$TP" t9 'archs=x86_64'
cat > "$TP/t9/FIX.sh" <<'FX'
#!/bin/sh
set -eu
sed -i '/ t9-/d' "$T4N_VP/common/shlibs"
echo "libt9.so.1 t9-${T4N_VERSION}_${T4N_REVISION}" >> "$T4N_VP/common/shlibs"
FX
syncfs() { T4N_TRUST_FIX=1 T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_sync' </dev/null 2>&1 | strip_ansi; }
out=$(syncfs)
eq "sync menjalankan FIX.sh (fase sync) → entri ada" "libc.so.6 glibc-2.0_1"$'\n'"libt9.so.1 t9-1.0_1" "$(cat "$VPD/common/shlibs")"
has "…melaporkan FIX dijalankan" "$out" "FIX: 1 run (pkg×arch) dijalankan"
out=$(syncfs)
eq "sync berulang idempoten (tidak menggandakan entri)" 1 "$(grep -c libt9 "$VPD/common/shlibs")"
echo "libmanual.so.1 manual-1_1" >> "$VPD/common/shlibs"
out=$(syncfs)
has "edit manual tidak dibuang diam-diam: ada cadangan" "$out" "cadangan diff"
check "…berkas cadangan memuat edit manual" grep -q libmanual "$VPD"/.git/t4n-fix-backup-*.patch
eq "…shlibs kembali upstream + FIX diterapkan ulang" "libc.so.6 glibc-2.0_1"$'\n'"libt9.so.1 t9-1.0_1" "$(cat "$VPD/common/shlibs")"
printf 'libc.so.6 glibc-2.0_1\n' > "$VPD/common/shlibs"
out=$(T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_sync' </dev/null 2>&1 | strip_ansi); rc=$?
has "sync tanpa kepercayaan (non-interaktif) → selesai, FIX dilewati dengan peringatan" "$out" "gagal saat sync"
rm -rf "$TP/t9"; out=$(syncfs)
eq "template dihapus → shlibs dipulihkan (fix_revert) & tidak diterapkan lagi" "libc.so.6 glibc-2.0_1" "$(cat "$VPD/common/shlibs")"

section "cmd_upload: subpackage dari <nama>_package()"
TP="$TMP/tpl-up2"; VPD="$TMP/vp-up2"; mk_vp "$VPD"; BP="$VPD/hostdir/binpkgs"
mk_tpl "$TP" t1 'foo-devel_package() { :; }' 'archs=x86_64'
: > "$BP/t1-1.0_1.x86_64.xbps"; : > "$BP/foo-devel-1.0_1.x86_64.xbps"
: > "$GH_LOG"
out=$(T4N_UPLOAD_VERSION=1.0_1 T_TPL="$TP" T_VP="$VPD" vdev_bash 'cmd_upload t1 < /dev/null' 2>&1 | strip_ansi)
has "subpackage dari *_package() ikut ter-upload" "$(cat "$GH_LOG")" "UPLOAD x86_64 $BP/foo-devel-1.0_1.x86_64.xbps"

# ═════════════════════════════════════════════════════════════════
t4n_summary vdev
