#!/usr/bin/env bash
# Proses satu tag: inventory → rencana → verifikasi → index+sign → upload → prune (TERAKHIR).
# Job ini memegang SIGN_KEY: DILARANG membaca/men-source template apa pun.
set -euo pipefail
export LC_ALL=C
: "${TAG:?}"; : "${SIGN_KEY:?}"; : "${GH_REPO:?}"
SIGNEDBY="${SIGNEDBY:-T4n Labs}"
YANK="${YANK:-}"

is_yanked(){
    local pkg="$1" ver_rev="$2" tag="$TAG" entry
    local -a entries
    [ -z "$YANK" ] && return 1
    IFS=',' read -ra entries <<< "$YANK"
    for entry in "${entries[@]}"; do
        case "$entry" in
            "${pkg}:${ver_rev}@${tag}") return 0 ;;
            "${pkg}:${ver_rev}@all") return 0 ;;
            "${pkg}:${ver_rev}") return 0 ;;
        esac
    done
    return 1
}

WORK="$(mktemp -d)"; KEY="$WORK/key.pem"
trap 'rm -rf "$WORK"' EXIT
printf '%s\n' "$SIGN_KEY" > "$KEY"; chmod 600 "$KEY"

# ── kalibrasi semantik `xbps-uhelper cmpver` ──
set +e
gt_out=$(xbps-uhelper cmpver 2.0_1 1.0_1 2>/dev/null); gt_rc=$?
lt_out=$(xbps-uhelper cmpver 1.0_1 2.0_1 2>/dev/null); lt_rc=$?
set -e
if [ "$gt_out/$gt_rc" = "$lt_out/$lt_rc" ]; then
  echo "ERROR: cmpver tidak membedakan versi — pruning dibatalkan demi keamanan"; exit 1
fi
ver_gt() {
  local o r
  set +e; o=$(xbps-uhelper cmpver "$1" "$2" 2>/dev/null); r=$?; set -e
  [ "$o/$r" = "$gt_out/$gt_rc" ]
}

# ── inventory (paginated) — nama + updated_at ──
rid=$(gh api "repos/$GH_REPO/releases/tags/$TAG" --jq .id)
gh api --paginate "repos/$GH_REPO/releases/$rid/assets" \
  --jq '.[] | [.name, .updated_at] | @tsv' > "$WORK/assets.tsv"
cut -f1 "$WORK/assets.tsv" > "$WORK/assets"
declare -A ts=()
while IFS=$'\t' read -r n t; do
  [[ "$n" =~ ^[A-Za-z0-9._+-]+$ ]] || continue
  ts["$n"]="$t"
done < "$WORK/assets.tsv"
has_repodata=no
if grep -qxF "$TAG-repodata" "$WORK/assets"; then has_repodata=yes; fi

fresh_sig() {
  local x="${ts["$1"]:-}" s="${ts["$1.sig2"]:-}"
  [ -n "$x" ] && [ -n "$s" ] && ! [[ "$s" < "$x" ]]
}

# ── kumpulkan .xbps ──
: > "$WORK/xbps"
while IFS= read -r fn; do
  case "$fn" in *.xbps) ;; *) continue ;; esac
  if ! printf '%s' "$fn" | grep -qE '^[A-Za-z0-9._+-]+$'; then
    echo "::error::$TAG: nama asset di luar [A-Za-z0-9._+-] dilewati: $fn"; continue
  fi
  base="${fn%.xbps}"; arch="${base##*.}"; pkgver="${base%.*}"
  if [ "$arch" != "$TAG" ] && [ "$arch" != noarch ]; then
    echo "::error::$TAG: arch '$arch' bukan tag ini, dilewati: $fn"; continue
  fi
  if ! name=$(xbps-uhelper getpkgname "$pkgver"); then
    echo "::error::getpkgname gagal: $fn"; continue
  fi
  printf '%s\t%s\t%s\n' "$name" "$pkgver" "$fn" >> "$WORK/xbps"
done < "$WORK/assets"

# ── .sig2 yatim ──
: > "$WORK/orphans"
while IFS= read -r fn; do
  case "$fn" in *.xbps.sig2) ;; *) continue ;; esac
  grep -qxF "${fn%.sig2}" "$WORK/assets" || printf '%s\n' "$fn" >> "$WORK/orphans"
done < "$WORK/assets"

delete_orphans() {
  local fn
  while IFS= read -r fn; do
    echo "  hapus .sig2 yatim: $fn"
    gh release delete-asset "$TAG" "$fn" -y || true
  done < "$WORK/orphans"
}

# ── tag tanpa satu pun .xbps: bersihkan ──
if [ ! -s "$WORK/xbps" ]; then
  if [ -s "$WORK/orphans" ] || [ "$has_repodata" = yes ]; then
    delete_orphans
    if [ "$has_repodata" = yes ]; then
      gh release delete-asset "$TAG" "$TAG-repodata" -y || true
      echo "::warning::$TAG: kini kosong (repodata dihapus)"
    fi
  else
    echo "==> $TAG: kosong, tidak ada yang dilakukan"
  fi
  exit 0
fi

# ── kandidat satu nama, urut menurun; pkgver sama → arch-spesifik dulu ──
sorted_candidates() {
  local name="$1" n pv fn i best cnt picked=0
  local -a pvs=() fns=()
  local -A used=()
  while IFS=$'\t' read -r n pv fn; do
    [ "$n" = "$name" ] || continue
    pvs+=("$pv"); fns+=("$fn")
  done < "$WORK/xbps"
  cnt=${#fns[@]}
  while [ "$picked" -lt "$cnt" ]; do
    best=-1
    for ((i = 0; i < cnt; i++)); do
      [ -z "${used[$i]:-}" ] || continue
      if [ "$best" -lt 0 ]; then best=$i; continue; fi
      if ver_gt "${pvs[$i]}" "${pvs[$best]}"; then
        best=$i
      elif [ "${pvs[$i]}" = "${pvs[$best]}" ] \
           && [[ "${fns[$i]}" == *".$TAG.xbps" ]] && [[ "${fns[$best]}" != *".$TAG.xbps" ]]; then
        best=$i
      fi
    done
    used[$best]=1; picked=$((picked + 1))
    printf '%s\n' "${fns[$best]}"
  done
}

mkdir -p "$WORK/repo"
download_one() {
  local fn="$1" tries=3 i=1 url auth=()
  url=$(gh release view "$TAG" -R "$GH_REPO" --json assets -q ".assets[] | select(.name==\"$fn\") | .url" 2>/dev/null || true)
  if [ -z "$url" ]; then
    echo "::warning::$TAG: asset tidak ditemukan di release: $fn"
    return 1
  fi
  # Cek apakah GH_TOKEN ada sebelum dimasukkan ke argumen curl
  if [ -n "${GH_TOKEN:-}" ]; then
    auth=(-H "Authorization: token $GH_TOKEN")
  fi
  while [ "$i" -le "$tries" ]; do
    if curl -fsSL "${auth[@]}" -H "Accept: application/octet-stream" "$url" -o "$WORK/repo/$fn"; then
      return 0
    fi
    echo "::warning::$TAG: gagal unduh $fn (percobaan $i/$tries), ulangi 2 detik..."
    sleep 2
    i=$((i + 1))
  done
  echo "::warning::$TAG: asset tidak dapat diunduh setelah $tries percobaan: $fn"
  return 1
}

verify_one() {
  local fn="$1" f="$WORK/repo/$1" want
  if ! bsdtar -xOf "$f" props.plist > "$WORK/props.plist" 2>/dev/null; then
    echo "::error::$TAG: props.plist tidak terbaca: $fn"
    rm -f "$f"; return 1
  fi
  want=$(python3 - "$WORK/props.plist" <<'PY'
import plistlib, sys
d = plistlib.load(open(sys.argv[1], "rb"))
print(f"{d.get('pkgver','')}.{d.get('architecture','')}.xbps")
PY
)
  if [ "$fn" != "$want" ]; then
    echo "::error::$TAG: nama asset '$fn' != isi paket '$want' — DITOLAK"
    rm -f "$f"; return 1
  fi
  return 0
}

# ── rencana: satu loop saja (NO duplikasi) ──
: > "$WORK/chosen"
: > "$WORK/prune_map"
: > "$WORK/rejected"
: > "$WORK/yanked"

while IFS= read -r name; do
  mapfile -t cands < <(sorted_candidates "$name")
  pick=""; idx=-1
  un_yanked=0
  for i in "${!cands[@]}"; do
    fn="${cands[$i]}"
    base="${fn%.xbps}"; pkgver="${base%.*}"
    ver_rev=""
    if [[ "$pkgver" == "${name}-"* ]]; then
      ver_rev="${pkgver#${name}-}"
    fi
    if [ -n "$ver_rev" ] && is_yanked "$name" "$ver_rev"; then
      echo "::notice::$TAG: yanked: $fn"
      printf '%s\n' "$fn" >> "$WORK/yanked"
      continue
    fi
    un_yanked=$((un_yanked + 1))
    if fresh_sig "$fn"; then pick="$fn"; idx=$i; break; fi
    if ! download_one "$fn"; then
      printf '%s\n' "$fn" >> "$WORK/rejected"
      continue
    fi
    if verify_one "$fn"; then pick="$fn"; idx=$i; break; fi
    printf '%s\n' "$fn" >> "$WORK/rejected"
  done

  if [ -z "$pick" ]; then
    if [ "$un_yanked" = 0 ]; then
      echo "::notice::$TAG: $name: semua kandidat di-yank — akan dihapus dari release"
    else
      echo "::warning::$TAG: $name: tidak ada versi lolos verifikasi — dibiarkan (tidak ada prune)"
    fi
    continue
  fi

  printf '%s\n' "$pick" >> "$WORK/chosen"
  for ((j = idx + 1; j < ${#cands[@]}; j++)); do
    printf '%s\t%s\n' "$pick" "${cands[$j]}" >> "$WORK/prune_map"
  done
done < <(cut -f1 "$WORK/xbps" | sort -u)

# ── gabungkan prune: kandidat di bawah pick + semua yang di-yank ──
{
  cut -f2 "$WORK/prune_map" 2>/dev/null || true
  cat "$WORK/yanked" 2>/dev/null || true
} | sort -u > "$WORK/prune"

if [ ! -s "$WORK/chosen" ] && [ ! -s "$WORK/yanked" ]; then
  echo "::error::$TAG: tidak ada paket lolos verifikasi"; exit 1
fi

# ── semua paket yanked (tidak ada chosen): hapus semua + repodata ──
if [ ! -s "$WORK/chosen" ] && [ -s "$WORK/yanked" ]; then
  echo "::warning::$TAG: semua paket di-yank — hapus semua .xbps + repodata"
  while IFS= read -r fn; do
    echo "  prune (yanked): $fn"
    gh release delete-asset "$TAG" "$fn" -y || true
    if grep -qxF "$fn.sig2" "$WORK/assets"; then
      gh release delete-asset "$TAG" "$fn.sig2" -y || true
    fi
  done < "$WORK/prune"
  delete_orphans
  if [ "$has_repodata" = yes ]; then
    gh release delete-asset "$TAG" "$TAG-repodata" -y || true
    echo "::warning::$TAG: repodata dihapus (tag kosong)"
  fi
  exit 0
fi

# ── unsigned = terpilih yang .sig2-nya belum ada / basi ──
: > "$WORK/unsigned"
while IFS= read -r fn; do
  fresh_sig "$fn" || printf '%s\n' "$fn" >> "$WORK/unsigned"
done < "$WORK/chosen"

# ── repodata stale? ──
repodata_stale=no
if [ "$has_repodata" = yes ]; then
  while IFS= read -r fn; do
    if [[ "${ts["$TAG-repodata"]:-}" < "${ts["$fn"]:-}" ]]; then repodata_stale=yes; break; fi
  done < "$WORK/chosen"
fi

echo "==> $TAG: pilih=$(wc -l < "$WORK/chosen") unsigned=$(wc -l < "$WORK/unsigned") prune=$(wc -l < "$WORK/prune") yanked=$(wc -l < "$WORK/yanked") ditolak=$(wc -l < "$WORK/rejected") yatim=$(wc -l < "$WORK/orphans")"

if [ ! -s "$WORK/unsigned" ] && [ ! -s "$WORK/prune" ] && [ ! -s "$WORK/orphans" ] \
   && [ "$has_repodata" = yes ] && [ "$repodata_stale" = no ]; then
  echo "==> $TAG: tidak ada yang perlu diproses"; exit 0
fi

# ── unduh sisa yang dipilih lalu verifikasi ──
: > "$WORK/verified"
while IFS= read -r fn; do
  if [ ! -f "$WORK/repo/$fn" ]; then
    if ! download_one "$fn"; then
      echo "::error::$TAG: gagal mengunduh berkas terpilih: $fn — dihentikan tanpa perubahan"
      exit 1
    fi
    if ! verify_one "$fn"; then
      echo "::error::$TAG: berkas tepercaya gagal verifikasi ulang: $fn — dihentikan tanpa perubahan"
      exit 1
    fi
  fi
  printf '%s\n' "$fn" >> "$WORK/verified"
done < "$WORK/chosen"

export XBPS_ARCH="$TAG"
mapfile -t pkgs < <(sed "s|^|$WORK/repo/|" "$WORK/verified" | sort)

echo "  [1/3] index"
xbps-rindex -a "${pkgs[@]}"
echo "  [2/3] sign repodata"
xbps-rindex --privkey "$KEY" --sign --signedby "$SIGNEDBY" "$WORK/repo"
echo "  [3/3] sign paket unsigned"
if [ -s "$WORK/unsigned" ]; then
  mapfile -t uns < <(sed "s|^|$WORK/repo/|" "$WORK/unsigned")
  xbps-rindex --privkey "$KEY" --sign-pkg "${uns[@]}"
fi
[ -f "$WORK/repo/$TAG-repodata" ] || { echo "ERROR: repodata tidak terbentuk"; exit 1; }

# ── upload repodata + sig2 baru DULU ──
up=("$WORK/repo/$TAG-repodata")
while IFS= read -r fn; do
  [ -f "$WORK/repo/$fn.sig2" ] || { echo "ERROR: $fn.sig2 tidak terbentuk"; exit 1; }
  up+=("$WORK/repo/$fn.sig2")
done < "$WORK/unsigned"
gh release upload "$TAG" "${up[@]}" --clobber

# ── prune TERAKHIR: hapus versi lama + semua yanked ──
while IFS= read -r fn; do
  echo "  prune: $fn"
  gh release delete-asset "$TAG" "$fn" -y || true
  if grep -qxF "$fn.sig2" "$WORK/assets"; then
    gh release delete-asset "$TAG" "$fn.sig2" -y || true
  fi
done < "$WORK/prune"
delete_orphans

echo "✓ $TAG selesai ($(wc -l < "$WORK/verified") paket terindeks)"