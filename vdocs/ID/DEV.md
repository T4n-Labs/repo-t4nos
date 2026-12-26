# Repositori T4n OS — Panduan Developer & Maintainer

Infrastruktur `repo-t4nos`: satu repositori GitHub untuk glibc dan musl, biner di
GitHub Releases, indeks di `json/`, semuanya otomatis lewat CI. Repositori ini
menghasilkan paket biner saja. Website ada di repositori terpisah (`repo-site`).

> Sumber kebenaran adalah kode. Kalau dokumen ini dan kode berbeda, kode yang
> menang lalu dokumen diperbaiki. Hal yang belum dibuktikan keluaran perintah
> ditandai "belum diverifikasi". Cuplikan status: 6 Desember 2026 (§12); klaim sisi GitHub/Cloudflare/website bertanggal 22–24 November dan belum diverifikasi ulang.

## 1. Aturan Emas

1. **Biner tidak pernah masuk git.** `.xbps`, `.xbps.sig2`, `<tag>-repodata` hidup
   di GitHub Releases. Git hanya berisi template, skrip, docs, `json/`,
   `keys/key.pem.pub`.
2. **Signing hanya di CI**, di job `process`, memakai `SIGN_KEY` dari Environment
   `signing`. Tidak pernah menyentuh mesin developer. `vdev/` tidak punya satu pun
   panggilan `xbps-rindex` atau akses kunci.
3. **Jangan edit release manual.** CI me-reconcile penuh: versi lama di-prune,
   entri indeks yatim dibangun ulang. Edit manual akan ditimpa.
4. **Rencana dulu, hapus terakhir.** Repodata + `.sig2` baru diupload sebelum
   asset lama dihapus, supaya client tidak pernah membaca indeks yang menunjuk
   file hilang.
5. **Template tidak pernah di-`source`.** Berasal dari pihak lain. Parse dengan
   `grep`/`sed`/`regex`. Job pemegang secret tidak boleh membaca template sama
   sekali — itu alasan ia memakai `sparse-checkout: .github/workflows`.

## 2. Struktur

```
repo-t4nos/
├── .github/workflows/
│   ├── process.yml             # workflow produksi (4 job; PEGANG SECRET)
│   ├── process-tag.sh          # per-tag: inventory → verifikasi → sign → prune (PEGANG SECRET)
│   ├── gen-json.py             # per-tag: repodata + template → packages.json
│   └── test.yml                # workflow TEST (contents: read, tanpa secret) → tests/run.sh
├── json/<tag>/packages.json    # ×9, di-commit balik oleh CI
├── keys/key.pem.pub            # satu-satunya file key yang publik
├── pkg-template/<pkg>/template # satu folder per paket
├── vdev/
│   ├── tools.sh                # dispatcher tipis
│   ├── DNS-check.sh            # uji domain/Worker read-only (§13)
│   ├── worker/index.js         # Cloudflare Worker `t4n-repo` (dikelola Founder)
│   └── src/
│       ├── common.sh           # path, konstanta, log, guard (name_safe, pkg_safe)
│       ├── template.sh         # parser template + ekspansi archs
│       ├── env.sh              # setup, sync, flag xbps-src
│       ├── build.sh            # menu paket/arsitektur + build
│       ├── upload.sh           # upload release + menu arch/versi + trigger CI
│       ├── rollback.sh         # rollback + yank (menu interaktif)
│       ├── git.sh              # push (rebase + retry) / tawaran pull-request
│       ├── list.sh             # status build lokal (`tools -l`)
│       └── search.sh           # `tools search <query>`
├── tests/                      # suite test resmi: `bash tests/run.sh` (§15)
│   ├── run.sh                  # runner lokal + CI; trap membersihkan /tmp
│   ├── lib.sh · t4n_testlib.py # pustaka bersama (bash / python)
│   ├── test_syntax.sh          # bash -n, sh -n, ast.parse, bashism, tab YAML
│   ├── test_runner.py          # perilaku run.sh: cleanup (juga saat SIGTERM), exit code
│   ├── test_invariants.py      # Invarian CLAUDE.md §2 (statis)
│   ├── test_workflows.py       # pin SHA, permissions, trigger workflow
│   ├── test_docs.py            # tautan, paritas ID↔EN, sinkron dengan kode
│   ├── test_parser_parity.py   # Bash/awk ≡ Python (field, archs, anti-glob)
│   ├── test_gen_json.py        # gen-json.py (version, size, xbps vs template)
│   ├── test_process_tag.py     # process-tag.sh via stub gh / xbps-*
│   └── test_vdev.sh            # vdev/ + setup.sh (sandbox)
├── vdocs/{EN,ID}/{DEV,USER}.md
├── setup.sh                    # one-liner untuk user
├── CONTRIBUTING.md / CONTRIBUTING.ID.md   # direncanakan, belum ada
└── README.md / README.ID.md
```

Hanya `*.yml` di `.github/workflows/` (`process.yml`, `test.yml`) yang diparse sebagai workflow. File `.sh`
dan `.py` di situ adalah helper biasa. File itu ditaruh di sana karena job `process`
memakai `sparse-checkout: .github/workflows`, jadi template kontributor tidak
pernah ter-checkout ke job pemegang secret — skrip yang dipanggil job itu karena
itu harus berada di dalam direktori tersebut.

### Release tag (9)

`x86_64` · `x86_64-musl` · `aarch64` · `aarch64-musl` · `armv6l` · `armv6l-musl` ·
`armv7l` · `armv7l-musl` · `i686`

Nama tag sama dengan string arsitektur XBPS, jadi `xbps-uhelper arch` langsung
memetakan ke tag tanpa tabel pencarian. `i686-musl` tidak disediakan.

### URL

| Kegunaan | URL |
|---|---|
| Website (repo-site) | `https://repo-web.t4nlabs.web.id/` |
| Endpoint XBPS | `https://repo.t4nlabs.web.id/<tag>` |
| Penyimpanan asset | `https://github.com/T4n-Labs/repo-t4nos/releases/download/<tag>` |

Endpoint XBPS adalah reverse proxy (Cloudflare Worker `t4n-repo`) di depan asset
release: `/<tag>/<file>` diteruskan ke `releases/download/<tag>/<file>`. GitHub
Pages tidak bisa melakukan ini, jadi domain harus berada di zona Cloudflare.
Worker hanya melayani 9 tag dan nama file `[A-Za-z0-9._+-]`; selain itu dijawab
404. Domain dan Worker hanya dikelola Founder. Worker mem-proxy (stream byte,
mendukung Range), bukan redirect untuk request file — terverifikasi `DNS-check.sh`
(§13).

## 3. Prasyarat

- Void Linux atau T4n OS (atau container `ghcr.io/void-linux/void-{glibc,musl}-full`)
- `git`, `gh` (sudah terautentikasi)
- `xbps-src` — diambil otomatis oleh `vdev/tools.sh -s`
- **Akses Write** ke `T4n-Labs/repo-t4nos` untuk upload asset dan menjalankan
  `workflow_dispatch`. Kontributor dengan akses `Read` bekerja lewat fork + PR.

## 4. Semantik `archs`

Pencocokan glob, identik dengan `xbps-src`.

| Isi | Hasil |
|---|---|
| tidak ditulis / kosong | semua 9 tag |
| `noarch` | semua 9 tag; dibuild sekali, di-fanout |
| `x86_64` | hanya x86_64 glibc |
| `x86_64*` | `x86_64` **dan** `x86_64-musl` |
| `x86_64* aarch64` | `x86_64`, `x86_64-musl`, `aarch64` |
| `~i686` | semua tag kecuali `i686` |
| `x86_64* ~x86_64-musl` | hanya `x86_64` |
| `all` | semua 9 tag (sama dengan `*`) |
| `all ~i686` | semua tag kecuali `i686` |
| `~~i686` | sama dengan `~i686` (jumlah `~` tidak dibedakan) |

⚠️ Paket C yang belum siap musl harus menulis arsitektur eksplisit; `*` membuat CI
mencoba build musl dan gagal.

⚠️ **`noarch` bukan aturan pukul rata.** Aman hanya bila paket tidak punya ELF
terkompilasi **dan** tidak ada dependensi dengan batas versi yang di-generate
otomatis. Contoh klasik: paket Python `build_style=python3-pep517` (mis. `letx`,
yang masih ada di `pkg-template/` pada snapshot ini) dapat membawa
`run_depends: python3>=3.14.0_1<3.15.0_1` yang di-generate dari host build;
menjadikannya `noarch` mengunci satu batas dari host yang bisa tidak terpuaskan
di arsitektur lain. Lihat §14.

**Kontrak parser.** Ada dua parser template — Bash/awk (`vdev/src/template.sh`) dan
Python (`.github/workflows/gen-json.py`) — dan keduanya **harus berperilaku
identik**; ubah keduanya sekaligus:

- Field: baris pertama yang cocok `^[ \t]*KEY=`. `#` memulai komentar hanya di
  luar kutip **dan** di awal nilai / setelah spasi-tab (`"https://x/#a"` dan
  `"A # B"` aman). Backslash meloloskan karakter berikutnya (kecuali dalam
  kutip tunggal). Jika kutip masih terbuka di akhir baris, nilai bersambung ke
  baris berikutnya (digabung dengan spasi) sampai kutip tertutup atau baris
  berikutnya adalah assignment `KEY=` lain. Lalu trim spasi/tab/CR dan buang
  **satu** pasang kutip pembungkus.
- `archs`: koma = spasi; kosong atau `noarch` (saja) = semua tag; token `all` = `*`;
  token berawalan satu atau lebih `~` = negasi; pola glob (`*`, `?`, `[..]`) tidak
  pernah di-glob terhadap isi direktori kerja; tanpa token positif = semua tag.

Verifikasi ekspansi tanpa bootstrap apa pun (`template.sh` hanya berisi definisi
fungsi, tidak punya mode `--selftest`):

```sh
bash -c '. vdev/src/common.sh; . vdev/src/template.sh; expand_archs "x86_64* ~x86_64-musl"'
# → x86_64
```

## 5. Membuat Paket Baru

`pkg-template/tpkg/template`:

```sh
# Template file for 'tpkg'
pkgname=tpkg
version=1.1.0
revision=1
short_desc="A user-friendly package manager wrapper for XBPS"
maintainer="gh0st4n<darskevoid@gmail.com>"
distributor="gh0st4n<darskevoid@gmail.com>"
license="BSD-2-Clause"
homepage="https://gitlab.com/t4n-pkg/tpkg/"
distfiles="https://gitlab.com/t4n-pkg/tpkg/-/archive/v${version}/tpkg-${version}.tar.gz"
checksum=b0873267cd08fefa9855a11e5f5207cff677a8781896bdafdf05ef5d3d450858

depends="xbps"

do_install() {
	vinstall tpkg 755 usr/bin

	vmkdir usr/lib/tpkg
	for _mod in core usage cmd_query cmd_pkg cmd_repo; do
		vinstall "lib/${_mod}.sh" 644 usr/lib/tpkg
	done

	vdoc README.md
	vlicense LICENSE
	vdoc docs/docs-user-id.md
	vdoc docs/docs-user-en.md
	vdoc docs/docs-dev-id.md
	vdoc docs/docs-dev-en.md
}

# Catatan buat maintainer:
# - "sudo" sengaja tidak dimasukkan ke $depends karena tpkg tetap jalan
#   di root tanpa sudo (lihat logic $SUDO di lib/core.sh). Kalau mau
#   memaksa sudo selalu tersedia di sistem non-root, uncomment baris ini:
# - "sudo" is intentionally omitted from $depends because tpkg still runs
#   as root without sudo (see the $SUDO logic in lib/core.sh). If you want
#   to force sudo to always be available on non-root systems, uncomment this line:
# depends="sudo"
```

Konvensi:

- `version` **tanpa** revisi. Benar: `version=1.1.0 revision=1`. Salah:
  `version=1.1.0_1`.
- Naikkan `revision` untuk perubahan template saja; reset ke `1` saat versi
  upstream baru.
- `distributor` menandai siapa yang mengemas (Let-X akan mengisinya untuk template
  pihak lain).
- Nama paket harus di dalam `[A-Za-z0-9._+-]` dan tidak boleh diawali `.` atau `-`
  (`pkg_safe`; `-b`, `-u`, dan `-sy` menolaknya, bukan sekadar warning). Lihat §9.
- Baris `# depends="sudo"` di akhir template hanyalah komentar; parser hanya
  membaca baris `KEY=` yang diawali (boleh berindentasi) di awal baris.
- `tpkg` adalah shell murni dengan `depends="xbps"` tanpa versi, jadi **cocok**
  untuk `archs=noarch` (satu build, di-fanout ke semua tag). Template saat ini
  **belum** mendeklarasikan `archs`, sehingga `-b tpkg` mengikuti semua 9 tag
  dan memicu cross-compiler; tambahkan `archs=noarch` bila ingin build sekali.

## 6. Alur Developer

`vdev/tools.sh` adalah dispatcher tipis; semua logika ada di `vdev/src/*.sh`.
Modul-modul itu hanya mendefinisikan fungsi — men-source-nya tidak menimbulkan
side effect, jadi CI dan Let-X bisa memakainya ulang dengan aman.

```sh
vdev/tools.sh -s              # setup 5 tahap: clone, qemu/prep-cross, bootstrap 9 arch
vdev/tools.sh -pc             # siapkan qemu + cross-toolchain (idempoten)
vdev/tools.sh -dr             # diagnosa qemu, cross-toolchain, masterdir, config repo
vdev/tools.sh -sy             # git pull + salin template baru/berubah (+ jalankan FIX.sh)
vdev/tools.sh -U              # bootstrap-update tiap masterdir yang ada
vdev/tools.sh -b <pkg>        # build
vdev/tools.sh -f <pkg>        # force rebuild (xbps-src -f)
vdev/tools.sh -c              # xbps-src clean: default + semua masterdir-*
vdev/tools.sh -z [-y]         # xbps-src zap: default + semua masterdir-* (konfirmasi)
vdev/tools.sh -rm [-y]        # hapus konfigurasi setup/prep-cross (interaktif)
vdev/tools.sh -u [pkg...] [-a arch...|all] # upload + trigger CI, lalu tawarkan push/PR
vdev/tools.sh -l [-v] [pkg...] # status build lokal: binary vs template
vdev/tools.sh -r <pkg> [ver] [-y] # rollback ke versi stabil sebelumnya
vdev/tools.sh --yank <pkg>:<ver_rev>[@arch] # hapus versi spesifik dari release
vdev/tools.sh search <query>  # cari template (nama/deskripsi)
```

`search` membaca `pkgname` dan `short_desc` dari setiap template (substring,
case-insensitive) dan menampilkan versi, revision, homepage, maintainer,
distributor, serta path template. `-rm` bersifat destruktif: ia dapat menghapus
service runit `t4n-binfmt`, mount `binfmt_misc`, paket QEMU user-mode, dan clone
`void-packages`; tanpa `-y` ia menanyakan komponen yang akan dihapus.

### Build

```sh
vdev/tools.sh -b                          # interaktif
vdev/tools.sh -b tpkg zvc                 # beberapa paket
vdev/tools.sh -b tpkg   -a aarch64       # satu arsitektur
vdev/tools.sh -b tpkg   -a all           # semua yang didukung
vdev/tools.sh -b tpkg   -a x86_64 i686   # beberapa
vdev/tools.sh -b zvc    -a 'x86_64*'     # x86_64 glibc + musl
```

Arsitektur yang diminta diiriskan dengan `archs` template; irisannya ditampilkan
sebelum build. Paket `noarch` dibuild sekali, pada target pertama yang dipilih.

### Status build lokal (`-l`)

```sh
vdev/tools.sh -l              # semua template
vdev/tools.sh -l tpkg zvc     # paket terpilih
vdev/tools.sh -l -v           # detail per arch
```

`-l` / `--list` hanya membaca `void-packages/hostdir/binpkgs` — sepenuhnya offline
dan tidak pernah memanggil API GitHub. Setiap template mendapat satu status:

| Status | Arti |
|---|---|
| `binary` | semua arch yang didukung sudah punya `.xbps` lokal |
| `partial` | sebagian arch sudah dibuild, sebagian belum |
| `template` | belum ada biner lokal |
| `no-arch` | template tidak mendukung satu arch pun |

`-v` / `--verbose` menampilkan daftar arch yang didukung beserta arch yang sudah
dibuild dan yang masih kurang. Biner `noarch` dihitung menutupi semua arch yang
didukung.

### Setup, prep-cross, doctor, update, force, clean, zap, remove

- **`-s` / `--setup`**: lima tahap: (1) bootstrap host, (2) aktifkan
  `XBPS_ALLOW_RESTRICTED=yes` di `void-packages/etc/conf`, (3) prep-cross
  (`_ensure_qemu`, `cross-vpkg-dummy`, dan cross-toolchain opsional;
  `T4N_YES=1` melewati prompt), (4) bootstrap 8 arsitektur lain, (5) ringkasan.
  Masterdir valid dilewati; masterdir partial dihapus lalu dibangun ulang.
  Tanpa qemu, target ARM dilewati dan exit code **1**; kegagalan arch lain juga
  exit 1 (arsitektur lain tetap dikerjakan).
- **`-pc` / `--prep-cross`**: memastikan qemu-user aktif, membangun
  `cross-vpkg-dummy`, memverifikasi cross-toolchain di repo host, lalu membangun
  yang belum ada. Idempoten; butuh `--setup` lebih dulu.
- **`-dr` / `--doctor`**: diagnosa read-only untuk `xbps-src`, qemu/binfmt,
  cross-toolchain (repo dan `hostdir/binpkgs`), status 9 masterdir, config repo
  di masterdir host, dan `cross-vpkg-dummy`. Butuh `--setup` lebih dulu.
- **`-b` / `-f` tidak menjalankan setup penuh.** `ensure_env` hanya memanggil `cmd_setup` bila
  clone, masterdir host, atau restricted belum ada; masterdir arsitektur lain dibuat `xbps-src`
  saat `-A` dipakai (§14). Setup yang gagal hanya menjadi peringatan.
- **`-U` / `--update`**: `xbps-src -A <arch> bootstrap-update` untuk tiap masterdir yang ada; exit 1 bila ada
  yang gagal atau belum ada masterdir.
- **`-f` / `--force`**: sama persis dengan `-b` tetapi memakai `xbps-src -f`. Keduanya satu implementasi
  (`_build_impl`), jadi validasi dan perilakunya tidak bisa menyimpang.
- **`-c` / `--clean`**: menjalankan `xbps-src clean` untuk masterdir default, lalu
  `xbps-src -A <arch> clean` untuk setiap `masterdir-*` yang ada (host dilewati
  karena sudah ditangani default). Exit 1 bila ada yang gagal.
- **`-z` / `--zap` `[-y]`**: menjalankan `xbps-src zap` untuk masterdir default, lalu
  `-A <arch> zap` untuk setiap `masterdir-*` lain yang ada. Semua masterdir terhapus;
  bootstrap ulang lama, maka konfirmasi diminta (stdin kosong = tidak). `-y` melewati
  pertanyaan.
- **`-rm` / `--remove` `[-y]`**: menghapus komponen yang dibuat setup/prep-cross:
  service runit `t4n-binfmt`, mount `binfmt_misc`, paket QEMU user-mode, dan/atau clone
  `void-packages` (termasuk `masterdir-*` dan `hostdir`). Tanpa `-y` ia menanyakan
  komponen; `-y` memilih semua. Jika paket `qemu` sistem terpasang, penghapusan QEMU
  tetap meminta konfirmasi terpisah.

### Rollback & Yank

```sh
vdev/tools.sh -r <pkg> [versi_revisi] [-y] # rollback noninteraktif
vdev/tools.sh -r          # rollback interaktif (pilih paket, versi, arch)
vdev/tools.sh --yank <pkg>:<ver_rev>[@arch] # hapus versi spesifik dari release
```

*   **`-r` / `--rollback`**: Memundurkan versi rilis ke versi stabil sebelumnya. Alur: tentukan paket/versi target (argumen atau menu) -> pilih arch (menu, atau semua arch yang didukung bila `-y`) -> build yang belum ada -> upload -> trigger CI dengan parameter `yank` untuk menghapus versi yang lebih tinggi secara otomatis. `[versi_revisi]` default `_1`; `-y` juga melewati konfirmasi. `T4N_ROLLBACK_ARCHS` dapat membatasi arch yang di-upload saat rollback.
*   **`--yank`**: Menghapus versi tertentu dari release tanpa mengubah template. Berguna jika ada rilis rusak. Format: `tpkg:1.1.0_2` (semua arch) atau `tpkg:1.1.0_2@x86_64` (arch spesifik).
*   **Pemilih Versi & Arch (`-u`)**: Saat melakukan upload (`-u`), jika ada lebih dari 1 versi biner `.xbps` di `hostdir/binpkgs`, tool akan memunculkan menu pemilihan (grid) untuk memilih versi mana yang akan di-upload. Setelah itu muncul menu arch yang hanya berisi arch dengan biner lokal; `[N] all` memilih semua arch yang tersedia, dan input kosong berarti all. `-a`/`--arch` langsung menentukan arch dan `-a all` melewati menu arch. `T4N_UPLOAD_VERSION=<versi_revisi>` melewati menu versi; `T4N_SKIP_CI_TRIGGER=1` hanya meng-upload tanpa men-trigger CI.

### FIX.sh (hook per-paket)

`pkg-template/<pkg>/FIX.sh` (opsional) dijalankan **di host** setelah template disalin ke
`srcpkgs/<pkg>` dan sebelum `xbps-src pkg`: pada `-b`/`-f` (fase `build`) dan pada `-sy` (fase
`sync`, untuk semua paket ber-FIX.sh). CWD = `void-packages/srcpkgs/<pkg>`; variabel:
`T4N_PKG`, `T4N_VERSION`, `T4N_REVISION`, `T4N_PHASE`, `T4N_VP`, `T4N_TPL`, `T4N_REPO`,
`T4N_HOST_ARCH`. Wajib **idempoten**. Contoh: `pkg-template/radare2/FIX.sh` mendaftarkan SONAME
ke `common/shlibs` (hook `pre-pkg/99-pkglint` menolak build bila entri tidak ada).

- **Berkas yang boleh dimutasi:** `FIX_MUTABLE` (`common/shlibs`). `-sy` memulihkannya ke
  upstream sebelum `git pull`, lalu menerapkan ulang semua FIX.sh. Diff sebelum dipulihkan
  disimpan di `void-packages/.git/t4n-fix-backup-*.patch` (bisa berisi edit manual Anda).
- **Keamanan:** FIX.sh ditulis kontributor tetapi berjalan langsung di host (bukan di chroot
  `xbps-src`, dan tidak pernah di CI). Karena itu hanya dijalankan bila **sha256-nya dipercaya**:
  ditanya sekali per isi (`void-packages/.git/t4n-fix-trusted`), isi berubah → ditanya lagi,
  tanpa terminal = tidak dipercaya. `T4N_TRUST_FIX=1` melewati pertanyaan (tidak disimpan).
  Variabel lingkungan bernama `*TOKEN*`, `*SECRET*`, `*KEY*`, `*PASSWORD*` dibuang sebelum FIX.sh
  jalan. Ditolak atau gagal → paket itu di-skip (exit 1), paket lain lanjut. **Tinjau FIX.sh di
  PR seperti kode**, bukan seperti data.
- CI tidak pernah membaca atau menjalankan FIX.sh, dan tes tidak mengeksekusi FIX.sh milik
  repo (hanya memeriksa sintaksnya; mekanismenya diuji dengan FIX.sh sintetis).

### Pemilihan flag (`src/env.sh: flags_for`) — diperbaiki dan diverifikasi 24 Nov 2026

`-A` = masterdir/host, `-a` = target cross. **`-a` menerima string arsitektur
LENGKAP, termasuk `-musl`.** glibc tidak punya suffix (`x86_64`, bukan
`x86_64-glibc`).

| Situasi | Flag |
|---|---|
| target **identik** dengan `HOST_ARCH` (string penuh) | tanpa flag (native) |
| base arch sama, libc berbeda | `-A <target lengkap>` |
| `i686` di host `x86_64`, libc sama | `-A i686` (masterdir 32-bit native) |
| base arch berbeda | `-a <target lengkap>`; ditambah `-A <hostbase>[-musl]` (libc target) **hanya bila libc host ≠ libc target** |

Hasil terverifikasi dari host `x86_64` (glibc):

| Target | Flag |
|---|---|
| `x86_64` | *(tanpa)* |
| `x86_64-musl` | `-A x86_64-musl` |
| `i686` | `-A i686` |
| `aarch64` | `-a aarch64` |
| `aarch64-musl` | `-A x86_64-musl -a aarch64-musl` |
| `armv6l` | `-a armv6l` |
| `armv6l-musl` | `-A x86_64-musl -a armv6l-musl` |
| `armv7l` | `-a armv7l` |
| `armv7l-musl` | `-A x86_64-musl -a armv7l-musl` |

Dari host `x86_64-musl` (dicek dengan meng-override `HOST_ARCH`): `x86_64` →
`-A x86_64`; `x86_64-musl` → tanpa flag; `aarch64` → `-A x86_64 -a aarch64`;
`aarch64-musl` → `-a aarch64-musl` (libc sama, **tanpa** `-A`).

Dua bug yang diperbaiki:

1. **`-a` dulu membuang `-musl`.** Target `armv6l-musl` menghasilkan `-a armv6l`,
   jadi paket yang dibangun sebenarnya **glibc** meskipun diminta musl — gagal
   diam-diam, bukan error. Sekarang `-a armv6l-musl`.
2. **`-A <hostbase>-glibc` tidak valid.** Host musl dengan target glibc dulu
   menghasilkan `-A x86_64-glibc`; string itu tidak ada di Void. Sekarang
   `-A x86_64`.

Keduanya terverifikasi **di tingkat pembangkitan flag**. Yang belum diuji:
`xbps-src` menerima `-A x86_64` dari host musl dan menghasilkan paket glibc yang
benar (host pengembang sekarang glibc, jadi arah itu belum pernah dijalankan).

Verifikasi tanpa build apa pun:

```sh
bash -c '. vdev/src/common.sh; . vdev/src/template.sh; . vdev/src/env.sh
         for a in "${ALL[@]}"; do printf "%-14s → %s\n" "$a" "$(flags_for "$a" | xargs)"; done'
```

### Sync

```sh
vdev/tools.sh -sy
```

`git pull --ff-only` pada `void-packages`, lalu menyalin template baru/berubah dari
`pkg-template/` ke `void-packages/srcpkgs/`. Nama yang disalin dicatat di
`void-packages/.git/t4n-staged` (di dalam `.git`, jadi tidak mengotori `git status`).
Template yang kemudian **dihapus** dari `pkg-template/` dibersihkan dari `srcpkgs/` pada
sync berikutnya; bila namanya ada di upstream Void, resep resmi dipulihkan lewat
`git checkout`. Pelacakan dimulai sejak sync pertama dengan versi ini — salinan lama
dari sebelum itu harus dibersihkan manual (`git -C void-packages status`).

Nama paket yang masuk ke operasi path divalidasi oleh `pkg_safe` (`name_safe` ditambah
"tidak diawali `.` atau `-`"); nama tidak aman ditolak dengan error. `-b` memvalidasi
semua nama dan keberadaan template **sebelum** clone/bootstrap `void-packages`.

### Upload

```sh
vdev/tools.sh -u tpkg                          # menu versi + arch (TTY)
vdev/tools.sh -u tpkg -a x86_64 x86_64-musl    # arch eksplisit, tanpa menu
vdev/tools.sh -u tpkg -a all                   # semua biner lokal, tanpa menu arch
```

1. `gh auth status`: belum login → error jelas dan upload/trigger dilewati (exit 1).
   Lalu cek akses write via `gh api repos/T4n-Labs/repo-t4nos --jq .permissions.push`;
   kegagalan API dilaporkan apa adanya, tidak dianggap "tanpa izin".
2. **Punya write:** mencocokkan file `.xbps` di `void-packages/hostdir/binpkgs`
   dengan `pkgname` + subpackage. Jika ada lebih dari 1 versi untuk paket yang sama,
   tool akan memunculkan **menu pemilihan versi** (grid UI) untuk memilih versi mana
   yang akan di-upload. **Menu arch** (`menu_upload_arch`) lalu hanya menampilkan arch
   yang benar-benar punya `.xbps` lokal; `[N] all` (N = jumlah arch tersedia + 1)
   memilih semuanya, dan input kosong berarti all. `-a`/`--arch` melewati menu;
   `-a all` berarti "semua biner lokal" secara eksplisit. Tool mengarahkannya ke tag
   (`noarch` → semua tag yang didukung; arsitektur di luar `archs` → warning dan
   dilewati), upload dengan `--clobber`, lalu men-trigger `process.yml` **sekali**
   dengan daftar tag yang tersentuh.
3. **Tanpa write:** upload dan trigger dilewati, dengan pemberitahuan bahwa
   maintainer akan build dan upload setelah PR di-merge.
4. Dua-duanya tetap menawarkan `git push`. Sebelum push, tool menjalankan `git pull
   --rebase --autostash`, mencoba push hingga 3× (jeda 2 detik), dan memakai
   `-u origin <branch>` untuk branch baru. Konflik rebase menampilkan langkah manual
   dan tidak membuat script crash atau mengubah exit code. Setelah itu tool menawarkan
   buka PR (helper `_git_offer_pr`) kalau `origin` bukan `T4n-Labs/repo-t4nos`.
   Tawaran aman tanpa TTY (EOF = "tidak") dan tidak mengubah exit code setelah upload
   sukses.

Subpackage dikenali dari `subpackages=` **dan** fungsi `<nama>_package()` (mis. `radare2-devel_package`); keduanya hanya dibaca, tidak dieksekusi.

Hanya file yang cocok dengan versi yang dipilih yang diupload; build lama di
`binpkgs` di-skip dengan warning. Template adalah sumber kebenaran, bukan "file
terbaru di folder". Urutan penting: **edit template → build → upload**.

Meng-upload ulang biner **dengan nama sama** (rebuild tanpa naik `revision`) didukung:
`--clobber` mengganti `.xbps`, dan CI mendeteksi `.xbps` yang lebih baru dari
`.sig2`-nya lalu menandatangani ulang. Tetap naikkan `revision` untuk perubahan yang
harus sampai ke pengguna — klien yang sudah menyimpan file bernama sama di cache tidak
mengunduhnya lagi.

Biner yang diupload **belum bertanda tangan**. CI yang menandatangani. Ada window
singkat di mana asset sudah ada tapi `.sig2`-nya belum — jangan umumkan rilis
sebelum workflow hijau. File `.sig2` lokal (dari kunci Anda sendiri) sengaja tidak
diupload: tanda tangan dengan kunci berbeda gagal verifikasi di client. CI
satu-satunya penanda tangan.

## 7. Pipeline CI/CD

### Trigger

- `push` ke `main` (path apa pun) — merekonsiliasi `json/<tag>/packages.json`
  dengan `pkg-template/**`; `commit` hanya meng-commit kalau hasilnya berbeda. Job
  `process` (signing) dilewati saat `push`, jadi hanya `prepare`, `json` dan
  `commit` yang jalan. Commit dari `commit` hanya menyentuh `json/**` dan memuat
  `[skip ci]`, jadi tidak bisa berulang.
- `workflow_dispatch` dengan input `tags` (default `all`) dan `yank` (default `""`) — dipanggil
  `vdev/tools.sh -u` (tags) atau `vdev/tools.sh -r` / `--yank` (tags + yank).
- `schedule` (`23 */6 * * *`) sebagai cadangan; no-op kalau tidak ada yang perlu
  diproses.

`process.yml` sengaja tanpa trigger `pull_request` dan tanpa `push` tanpa filter: upload
asset release tidak memicu event apa pun, dan event yang dibuat `GITHUB_TOKEN` tidak
memicu workflow lain. `concurrency: { group: repo-process, cancel-in-progress: false }`
membuat run antri.

`test.yml` adalah workflow lain yang boleh memakai `push`/`pull_request`
(persetujuan eksplisit; terisolasi dari `process.yml`, `contents: read`, tanpa secret;
lihat §15).

### Job

| # | Job | Secret | Baca template | Tugas |
|---|---|---|---|---|
| 1 | `prepare` | tidak | tidak | resolve tag, buat yang belum ada (idempotent) |
| 2 | `process` ×9 | **ya** | **tidak** | index, sign, prune per tag |
| 3 | `json` ×9 | tidak | ya | repodata + template → `packages.json` |
| 4 | `commit` | tidak | tidak | commit `json/**` sekali, hanya kalau berubah |

⚠️ **Jebakan shell container (§14):** container Void menjalankan blok `run` dengan
`sh`, yang tidak mengenal `pipefail`. Step job `json` yang diawali
`set -euo pipefail` karena itu memakai `shell: bash` (sudah diterapkan di
`process.yml`; pertahankan). Job `process` tidak kena karena `pipefail`-nya ada di
dalam `process-tag.sh`, dipanggil dengan `bash`.

### Izin dan pin di `process.yml`

- `permissions` default `contents: read`; `prepare`, `process`, dan `commit` menaikkan
  sendiri ke `contents: write` (buat release / upload-hapus asset / push `json/`),
  `json` tetap `contents: read`.
- Action dipin ke SHA commit (`checkout` v4.3.1, `upload-artifact` v4.6.2,
  `download-artifact` v4.3.0); perbarui dengan sengaja, jangan kembali ke tag mengambang.
- `persist-credentials: false` pada checkout job `process` (pemegang secret) dan `json`.
- Image container: `ghcr.io/void-linux/void-{glibc}-full:${{ vars.VOID_IMAGE_TAG || 'latest' }}`.
  Untuk memin, set variabel repo `VOID_IMAGE_TAG` ke tag bertanggal. Selama belum
  diset, image jatuh ke `latest` (**tidak terpin**; lihat §12).

### Isi job `process` (per tag)

```
inventory   daftar asset (nama + updated_at) via API paginated
rencana     per nama paket, telusuri kandidat versi tertinggi → terendah
            (xbps-uhelper getpkgname / cmpver — bukan regex)
            is_yanked = true → skip langsung (tambahkan ke daftar prune)
            tepercaya = .sig2 ada DAN tidak lebih tua dari .xbps → dipilih tanpa unduh
            selain itu (tanpa .sig2, atau .xbps lebih baru dari .sig2) → unduh + verifikasi
verifikasi  baca props.plist di dalam .xbps; nama asset harus persis
            <pkgver>.<architecture>.xbps; gagal → DITOLAK (dibiarkan, TIDAK dihapus),
            penelusuran lanjut ke versi di bawahnya
prune       file yang di-yank + kandidat DI BAWAH versi terpilih yang lolos verifikasi
unsigned    = terpilih tanpa .sig2 segar
skip        unsigned & prune kosong, repodata ada dan tidak lebih tua dari .xbps
            → hanya hapus .sig2 yatim, selesai
[1/3] index xbps-rindex -a *.xbps            → <tag>-repodata
[2/3] sign  xbps-rindex --sign               → kunci publik masuk ke repodata
[3/3] sign  xbps-rindex --sign-pkg           → .sig2 hanya untuk yang unsigned
upload      repodata + .sig2 baru DULU
prune       hapus .xbps + .sig2 lama TERAKHIR, lalu .sig2 yatim
```

Detail yang perlu diketahui:

- **Retry unduhan.** Setiap unduhan asset dicoba hingga 3× (jeda 2 detik). Jika semua
  percobaan gagal, asset dicatat sebagai `rejected` dan penelusuran lanjut ke kandidat
  berikutnya; job hanya `exit 1` bila asset yang sudah **terpilih** gagal diunduh.
- **Kalibrasi `cmpver`.** Daripada mengasumsikan apakah `xbps-uhelper cmpver`
  melapor lewat stdout atau exit code, skrip menjalankan dua probe yang jawabannya
  sudah diketahui lalu mencocokkan signature-nya. Kalau kedua probe terlihat
  identik, pruning dibatalkan daripada berisiko menghapus versi yang salah.
- **Verifikasi gagal tidak menghapus apa pun.** Versi terbaru yang ditolak dibiarkan
  di release, versi lama yang valid tetap dipakai dan tidak di-prune. Kalau satu nama
  paket tidak punya versi lolos sama sekali, hanya muncul peringatan dan semua
  berkasnya dibiarkan; kalau **tidak ada** paket lolos di tag itu, job gagal
  (`exit 1`). Asset yang ditolak tidak membuat repodata diunggah ulang setiap run;
  perbaiki dengan upload ulang bernama benar lalu hapus yang salah secara manual.
- **Upload ulang nama sama.** `.xbps` yang `updated_at`-nya lebih baru dari `.sig2`-nya
  dianggap basi: diverifikasi ulang, di-index ulang, dan `.sig2`-nya dibuat ulang.
- **`.sig2` yatim** (pasangan `.xbps`-nya sudah tidak ada) dihapus di akhir, setelah upload.
- **Berkas tepercaya yang gagal verifikasi ulang** (anomali) menghentikan job tanpa
  mengubah apa pun.
- **Tag kosong.** Kalau tidak ada `.xbps` sama sekali, `.sig2` yatim dan repodata
  basi dihapus supaya client tidak membaca indeks yang menunjuk file terhapus.
- **Yank.** Jika parameter `yank` diset (mis. `tpkg:1.1.0_2`), versi spesifik tersebut akan di-skip dan dimasukkan ke daftar prune, yang secara efektif menghapusnya dari indeks dan rilis setelah indeks baru ditandatangani.

### Skema `packages.json`

`json/<tag>/packages.json` adalah array JSON. Metadata diambil dari `index.plist`
di dalam repodata; field yang tidak ada di sana diambil dari template.

```json
[
  {
    "name": "tpkg",
    "version": "1.1.0",
    "revision": "1",
    "arch": "x86_64",
    "archs": [
      "x86_64",
      "x86_64-musl",
      "aarch64",
      "aarch64-musl",
      "armv6l",
      "armv6l-musl",
      "armv7l",
      "armv7l-musl",
      "i686"
    ],
    "size": 18366,
    "category": "xbps",
    "desc": "A user-friendly package manager wrapper for XBPS",
    "homepage": "https://gitlab.com/t4n-pkg/tpkg/",
    "maintainer": "gh0st4n<darskevoid@gmail.com>",
    "distributor": "gh0st4n<darskevoid@gmail.com>",
    "license": "BSD-2-Clause",
    "depends": [
      "json-c",
      "curl>=7.0"
    ],
    "makedepends": [
      "cmake",
      "meson"
    ],
    "hostmakedepends": [
      "pkg-config"
    ]
  }
]
```

| Field | Sumber |
|---|---|
| `name` | `pkgname` |
| `version` | dari `pkgver` repodata (`<nama>-<versi>_<revisi>` → versi tanpa revisi); kategori `template`: field `version` template |
| `revision` | dari `pkgver` repodata (`<nama>-<versi>_<revisi>` → revisi); kategori `template`: field `revision` template |
| `arch` | nama tag |
| `archs` | `archs` template, sudah di-expand (kontrak §4); subpackage tanpa template fallback ke `[tag]` |
| `size` | ukuran asset `.xbps` (byte); cadangan `filename-size` repodata; `null` untuk `template` |
| `category` | `xbps` (biner ada di tag ini) atau `template` (hanya template, biner belum dibangun) |
| `desc` | `short_desc` (repodata, cadangan template) |
| `homepage`, `maintainer`, `license` | repodata, cadangan template |
| `distributor` | hanya dari template |
| `depends`, `makedepends`, `hostmakedepends` | hanya dari template; token dipisah spasi sebagai array string; `[]` bila tidak ada |

JSON **tidak** memuat `filename`, `url`, atau `status`; URL unduhan dibentuk klien dari
`<BASE>/<tag>/<pkgver>.<arch>.xbps`.

Subpackage (`-dbg`, `-doc`, `-devel`) tidak punya template sendiri, jadi `archs`
mereka fallback ke `[tag]`.

## 8. Kunci

```sh
ssh-keygen -t rsa -b 4096 -m PEM -f key.pem -N ""
cp key.pem.pub keys/key.pem.pub
gh secret set SIGN_KEY --env signing -R T4n-Labs/repo-t4nos < key.pem
```

- Backup `key.pem` offline. File itu ada di `.gitignore`. **Jangan pernah commit.**
- Environment `signing` dimaksudkan dibatasi ke branch `main`. Per 24 Nov 2026
  pembatasan branch **belum dikonfigurasi** (§12); secret ada dan signing jalan,
  tapi jaminan "hanya main" belum ditegakkan.
- Hanya `keys/key.pem.pub` yang publik. `ssh-keygen` menulisnya dalam format
  OpenSSH (`ssh-rsa AAAA…`). Fingerprint yang diumumkan adalah fingerprint
  **XBPS**: ambil dari prompt impor kunci pertama (§12), bukan dari
  `ssh-keygen -l`.
- Umumkan fingerprint (README + website) supaya user bisa memverifikasi impor
  pertama.

**Rotasi:** generate kunci baru → update secret → dispatch `process.yml` dengan
`tags=all` (semua paket di-sign ulang) → umumkan fingerprint baru → user menghapus
`.plist` lama dan sync ulang.

## 9. Karakter Nama File — Terverifikasi

Diuji pada release sementara:

| Diupload | Tersimpan | URL download |
|---|---|---|
| `libfake++-1.0_1.x86_64.xbps` | utuh | raw `+` **200**, `%2B` **200** |
| `libsigc++-2.0_1.x86_64.xbps` | utuh | — |
| `gtk+3-3.24_1.x86_64.xbps` | utuh | — |
| `foo~bar-1.0_1.x86_64.xbps` | `foo.bar-1.0_1.x86_64.xbps` | nama rusak |

`+` aman; paket seperti `libstdc++`, `gtk+3`, `libsigc++` boleh dipaketkan di sini.
`~` di-rename menjadi `.`.

Bagian berbahayanya: hasil rename `foo.bar-...` justru **lolos** allowlist
karakter, karena `.` legal — sementara `props.plist` di dalam paket tetap menulis
`foo~bar-1.0_1`. Repodata lalu menunjuk file yang tidak ada dan client dapat 404.

Itu sebabnya pagar sebenarnya adalah **verifikasi nama**, bukan blocklist
karakter: setelah download, baca `props.plist` dan wajibkan nama asset sama persis
dengan `<pkgver>.<architecture>.xbps`. Parsing plist adalah parsing data, bukan
eksekusi kode, jadi tetap aman di dalam job pemegang secret.

Karakter di luar `[A-Za-z0-9._+-]` ditolak di awal. `:`, spasi, dan tanda kurung
belum diuji — jangan diasumsikan aman. Worker memakai allowlist yang sama: nama di
luar itu dijawab 404 walaupun file-nya ada di release.

## 10. Checklist Rilis

- [ ] Template benar: `archs`, `checksum`, konvensi `version` / `revision`
- [ ] Kalau menyentuh parser: jalankan `expand_archs` pada contoh §4, hasil cocok
- [ ] Kalau menyentuh `flags_for`: jalankan verifikasi §6, keluaran cocok tabel
- [ ] `bash tests/run.sh` hijau di lokal, dan job `test` hijau di PR (§15)
- [ ] Build lokal di host plus minimal satu target cross
- [ ] `vdev/tools.sh -u <pkg>` → workflow ter-trigger
- [ ] Semua job CI hijau (`gh run watch -R T4n-Labs/repo-t4nos`)
- [ ] `json/<tag>/packages.json` memuat paket dengan `category: xbps` untuk arsitektur yang diharapkan (dan tampil di website)
- [ ] `xbps-install -S && xbps-install <pkg>` sukses di sistem uji bersih
- [ ] Versi lama hilang dari release tag (`gh release view <tag>`)

## 11. Troubleshooting

| Gejala | Penyebab / perbaikan |
|---|---|
| Job `json`: `set: Illegal option -o pipefail` | container menjalankan `sh`; pastikan step itu tetap memakai `shell: bash` (§14) |
| `::error::… DITOLAK` di job `process` | nama asset ≠ isi paket; asset dibiarkan dan versi lama yang valid tetap dipakai. Upload ulang dengan nama benar, hapus yang salah manual |
| Client: signature gagal setelah upload ulang nama sama | `.xbps` lebih baru dari `.sig2`; CI menandatangani ulang di run berikutnya — percepat dengan `gh workflow run process.yml -R T4n-Labs/repo-t4nos -f tags=<tag>` |
| `bash tests/run.sh` gagal di lokal tapi hijau di CI (atau sebaliknya) | cek versi `bash` (≥ 4.4), `python3` (≥ 3.8), dan varian `awk` (mawk vs gawk); jalankan satu suite (`bash tests/run.sh -v vdev`) atau satu uji (`python3 tests/test_process_tag.py ProcessTag.<nama_uji> -v`) — §15 |
| Job `test` merah di PR | buka log job `test`; tiap kegagalan menyebut berkas dan uji. Kalau `test_invariants` yang gagal, perubahan melanggar `CLAUDE.md` §2 — perbaiki perubahannya, jangan melemahkan tesnya. Suite `docs` merah dengan pesan `tests/` tidak ada → `CLAUDE.md` di repo versi lama |
| `FIX: <pkg>/FIX.sh belum dipercaya` | normal untuk FIX.sh baru/berubah: tinjau `pkg-template/<pkg>/FIX.sh`, jawab `y` (disimpan per hash). Tanpa terminal pakai `T4N_TRUST_FIX=1` — hanya setelah ditinjau |
| `tools -s` selesai dengan exit 1 | ada arsitektur yang gagal di-bootstrap, atau target ARM di-skip karena qemu tidak tersedia; perbaiki penyebabnya (pasang qemu untuk target ARM) lalu ulangi `tools -s` (yang sudah ada dilewati) |
| Job musl gagal | paket belum siap musl → tulis archs eksplisit, atau perbaiki build |
| Build ARM di-skip | `nocross=` di template — wajar, atau adaptasi untuk cross |
| Build cross berjam-jam | toolchain dibangun dari source; cek `xbps-query -Rs cross-…` dulu (§14) |
| `props.plist` tidak terbaca | asset bukan paket xbps valid (mis. dummy tes) |
| Nama asset ≠ isi paket | GitHub me-rename karakter; ganti nama paket |
| Tag kosong / sync 404 | belum ada paket masuk tag itu; build tool `noarch` dulu |
| 404 lewat `repo.t4nlabs.web.id` tapi URL release normal | domain/Worker belum aktif atau DNS salah → pakai URL release, hubungi Founder |
| Install gagal tepat setelah `-u` | biner belum di-sign; tunggu workflow selesai |
| `commit json` warning 3× | branch protection menolak push bot; izinkan Founder + `github-actions` bypass, atau hapus syarat PR |
| Website basi | indeks belum dibuat ulang; cek job `json` dan `commit` |
| Domain terlihat bermasalah | jalankan `bash vdev/DNS-check.sh` dan cocokkan dengan §13 |

## 12. Status Implementasi

Diperbarui 6 Desember 2026. Setiap baris "terverifikasi" punya bukti keluaran
perintah, uji di sandbox, atau log CI; yang lain ditandai eksplisit.

### Terverifikasi

| Item | Bukti |
|---|---|
| `flags_for` benar untuk 9 target dari host `x86_64`; host `x86_64-musl`, `i686`, `aarch64` dicek lewat override `HOST_ARCH` | keluaran uji (25 Nov), cocok tabel §6 |
| **Signing berjalan** — tag punya `.xbps` + `.sig2` + `<tag>-repodata` | screenshot Releases (`tpkg-1.1.0_1`, lalu `_2`) (24 Nov) |
| `FINGERPRINT` di `setup.sh` = MD5 blob `keys/key.pem.pub` | dihitung ulang (25 Nov) |
| `json/<tag>/packages.json` ×9 sudah ter-commit CI | `ls json/*` |
| `.github/workflows/` = 4 file (`process.yml`, `process-tag.sh`, `gen-json.py`, `test.yml`); `vdev/src/` = 9 modul (ditambah list.sh); `tests/` = 12 berkas | `ls`, `test_invariants` |
| `process.yml` = 4 job; step `json` memakai `shell: bash`; `permissions` per job; action dipin SHA | `grep` + `yaml.safe_load` |
| **`bash tests/run.sh`: 9 suite, 465 pemeriksaan, semuanya lulus** (syntax 45, runner 8, invarian 26, workflow 15, docs 14 [1 dilewati bila `CLAUDE.md` tidak ada di repo], paritas parser 11, gen-json 15, process-tag 29, vdev 302) | keluaran lokal 6 Des 2026 (bash 5.2, python 3.12) |
| Parser Bash/awk ≡ Python: kasus tepi `#`/kutip/escape/trim, `archs` (`""`, `noarch`, `all`, `*`, `~`, `~~`, koma/spasi), anti-glob terhadap cwd, resep "beracun" tidak dieksekusi | `tests/test_parser_parity.py` |
| `process-tag.sh` (stub): re-upload nama sama → re-sign, versi baru gagal verifikasi tidak menghapus versi lama, tanpa churn pada run berikutnya, `.sig2` yatim, tag kosong, berkas tepercaya korup, upload sebelum delete (Invarian 4), `SIGN_KEY` tidak bocor dan berkas kunci dihapus, parameter `yank` berhasil skip & prune. | `tests/test_process_tag.py` |
| `vdev/` + `setup.sh` (sandbox): guard nama, menu `08`/`09`, validasi sebelum setup, `cmd_setup` (9 masterdir, restricted, exit code), `ensure_env`, `-U`/`-c`/`-z`/`-f`, FIX.sh (trust, env bersih, kegagalan), `cmd_sync` (pemulihan upstream + cadangan), routing `cmd_upload` termasuk `*_package()` dan pemilih versi, `cmd_rollback` dan `cmd_yank`, `git_offer`, `setup.sh` | `tests/test_vdev.sh` |
| `run.sh` membersihkan `/tmp` (juga setelah SIGTERM), tidak menulis ke repo, menghapus token dari lingkungan | `tests/test_runner.py` |
| Efektivitas tes: 38 mutasi (bug yang pernah ditemukan dan pelanggaran Invarian) disuntikkan ke salinan repo (mutation check) — semuanya membuat suite gagal | skrip sekali pakai di luar repo, 27–28 Nov |
| `test.yml` valid (`yaml.safe_load`), terpisah dari `process.yml`, `contents: read`, tanpa secret, action dipin SHA | `test_workflows`, `test_invariants` |
| `bash -n`, `sh -n`, `ast.parse`, `yaml.safe_load`, JSON valid | keluaran perintah |

### Belum selesai / belum diterapkan

| Item | Keadaan |
|---|---|
| `xbps-install -S` end-to-end lewat domain | belum dilakukan |
| Perilaku nyata `gh release upload --clobber` (apakah `updated_at` `.xbps` maju) dan `xbps-uhelper cmpver` dengan `pkgver` penuh | hanya diuji dengan stub; verifikasi di CI nyata |
| Image container Void tidak terpin | variabel repo `VOID_IMAGE_TAG` belum diset → `latest` |
| Worker + domain aktif | `DNS-check.sh` 14/14 (22 Nov), belum diverifikasi ulang |
| Branch protection, ruleset | **tidak ada** (24 Nov, belum diverifikasi ulang) — ditunda sampai repo terbukti dipakai publik |
| Environment `signing` dibatasi ke `main` | `deployment-branch-policies` 404 (24 Nov) → belum dibatasi |
| `CONTRIBUTING*`, LICENSE | belum ada / belum diputuskan |
| Tag `armv6l-musl`, `armv7l-musl` | belum ada paket biner → `xbps-install -S` 404 untuk arsitektur itu |
| `./tools` dan `./vdev/tools` (tanpa `.sh`) | `tools.sh` bisa me-resolve symlink, tetapi symlink-nya tidak ada di repo |
| Aturan wajib `archs=noarch` | **belum diterapkan** — template `tpkg` saat ini tidak menulis `archs`; tambahkan `archs=noarch` untuk paket script murni |
| PyYAML di mesin dev | tidak terpasang → pakai probe struktural di §14 (suite memakai PyYAML hanya bila ada) |
| `test.yml` di GitHub Actions sungguhan | **belum diverifikasi ulang**; yang terverifikasi hanya suite lokal 9/9 hijau (465 pemeriksaan) |
| `shellcheck` | opsional (`T4N_SHELLCHECK=1 bash tests/run.sh syntax`), belum dijalankan (tidak terpasang di sandbox) |
| Di luar cakupan suite | `DNS-check.sh` (butuh jaringan), `vdev/worker/index.js` (hanya allowlist dan daftar tag, statis), perilaku nyata `xbps-src` / `gh` / `xbps-rindex` |
| Platform suite | hanya Linux (GNU `stat -c`, `find -printf`); macOS/BSD tidak didukung |
| `-s` (9 masterdir), `-U`, `-z`, dan `radare2/FIX.sh` terhadap `xbps-src` nyata | klaim 24 Nov; tidak dijalankan ulang dalam audit ini |
| Cakupan `zap` / penamaan masterdir host | `zap` menghapus masterdir default lalu setiap `masterdir-*` yang ada; penamaan masterdir host di `xbps-src` nyata belum diverifikasi |
| `flags_for` dari host `i686` untuk target musl menghasilkan `-A i686-musl` (arsitektur yang tidak disediakan Void) | tidak diuji dan tidak diubah; host i686 tidak lazim |

Urutan tersisa: set `VOID_IMAGE_TAG` → verifikasi `--clobber`/`updated_at` di CI nyata →
`xbps-install -S` di sistem bersih dengan conf **manual ke domain** → hardening
(branch protection, pembatasan Environment).

**Penting:** `setup.sh` secara default menunjuk domain (Worker), jadi menjalankannya
menguji Worker. Kalau `T4N_BASE` di-override ke URL release, Worker tidak ikut diuji.
Tes end-to-end bisa menulis conf manual:

```sh
echo 'repository=https://repo.t4nlabs.web.id/x86_64' | sudo tee /etc/xbps.d/10-t4nos.conf
sudo xbps-install -S
```

## 13. Verifikasi Domain `repo.t4nlabs.web.id`

`vdev/DNS-check.sh` menguji domain tanpa biner XBPS. Skrip hanya membaca, jadi
aman dijalankan siapa pun yang punya `curl` (dan `dig` untuk bagian DNS).

```sh
bash vdev/DNS-check.sh                  # DNS, TLS, perilaku Worker
PROBE=ping.txt bash vdev/DNS-check.sh   # + uji proxy 200 / Range / isi identik
```

Variabel opsional: `BASE`, `WEB`, `GH`, `TAG` (default `x86_64-musl`), `PROBE`.
Skrip keluar dengan kode 0 hanya bila semua uji lulus.

| Kelompok | Yang diuji |
|---|---|
| DNS | NS `t4nlabs.web.id` di Cloudflare; `repo` tidak mengarah ke GitHub Pages |
| Worker | `/` → 302 ke website; `/<tag>` dan `/<tag>/` → 302 ke halaman release; tag tak dikenal → 404; nama file tak valid → 404; POST → 405 |
| Proxy | HEAD/GET → 200, Range → 206, isi lewat domain sama dengan isi dari GitHub (hanya dengan `PROBE`) |

Uji proxy dengan file nyata (butuh akses write, jadi Founder yang menjalankan):

```sh
echo ping-ok > ping.txt
gh release upload x86_64-musl ping.txt -R T4n-Labs/repo-t4nos
PROBE=ping.txt bash vdev/DNS-check.sh
gh release delete-asset x86_64-musl ping.txt -R T4n-Labs/repo-t4nos -y
```

CI mengabaikan asset selain `.xbps`, jadi `ping.txt` tidak mengganggu, tetapi
tetap hapus setelah selesai. `<tag>-repodata` berstatus 404 selama belum ada paket
yang diproses; itu normal, bukan kegagalan domain.

Hasil acuan (22 November 2026): 14 lulus, 0 gagal.

## 14. Jebakan Build & CI — Terverifikasi

### `sh`, bukan `bash`, di dalam container Void

Log CI job `json` (23 Nov 2026):

```
shell: sh -e {0}
1: set: Illegal option -o pipefail
Error: Process completed with exit code 2.
```

Runner tidak mengenali container Void sebagai distro ber-bash default, jadi blok
`run` dijalankan dengan `sh`. `set -o pipefail` tidak dikenal di sana → step mati
di baris 1, sebelum perintah apa pun jalan. Saat itu **semua 9 job `json` gagal**; sudah diperbaiki.

Perbaikan (sudah diterapkan): `shell: bash` pada step yang blok `run`-nya diawali
`set -euo pipefail`. `bash` sudah dipasang step **Install tools** yang hijau, jadi
step sesudahnya boleh memakainya. Jangan pakai `defaults.run.shell: bash` di level
job — itu memaksa Install tools memakai bash sebelum bash terpasang.

### `CTRL+C` pada Menu Interaktif

Menekan `CTRL+C` saat prompt menu sedang menunggu input dulu menyebabkan `read: Input/output error`. Ini sudah diperbaiki dengan menambahkan `trap '...' INT` di bagian atas `tools.sh` dan menggunakan helper `_read_prompt` yang aman untuk menekan error I/O bash saat sinyal ditangkap.

### Toolchain cross bisa dibangun dari source

```
ERROR: Could not find package 'cross-aarch64-linux-gnu'
=> xbps-src: installing cross compiler: cross-aarch64-linux-gnu ...
```

Kalau toolchain cross tidak tersedia sebagai paket biner, `xbps-src` membangunnya
dari source: binutils, GCC dua tahap, header libc. Itu **1–3 jam** per target di
laptop, bukan menit. Cek dulu sebelum mencoba cross:

```sh
xbps-query -Rs cross-aarch64-linux-gnu
xbps-query -Rs cross-armv7l-linux-gnueabihf
```

Untuk paket shell/script murni, kerja ini nol manfaat — lihat butir berikut.

### Paket script tanpa `archs=noarch` memicu build cross yang sia-sia

`tpkg` berisi shell plus modul `.sh` dengan `depends="xbps"` tanpa versi. Template
saat ini (`revision=1`) **tidak** mendeklarasikan `archs`, jadi `-b` menganggapnya
mendukung semua 9 tag dan membangun 9 kali termasuk 5 target cross — memicu build
GCC di atas hanya untuk menyalin enam file `.sh`. Tambahkan `archs=noarch` pada
template paket script murni agar hanya dibangun sekali lalu di-fanout.

Satu build `noarch` menghasilkan satu `.noarch.xbps` yang di-fanout oleh `cmd_upload`
ke semua tag yang didukung. **Ini menghemat waktu build, bukan storage**: file yang
sama disimpan sekali per tag (9×).

⚠️ **Jangan terapkan aturan pukul rata ini.** Paket Python dengan
`build_style=python3-pep517` (contoh: `letx`, masih di `pkg-template/`) dapat membawa `run_depends: python3>=3.14.0_1<3.15.0_1` di `index.plist`-nya
— batas yang di-generate otomatis dari python3 yang ada di masterdir saat build.
Menjadikannya `noarch` berarti satu file membawa satu batas turunan host, yang bisa
tidak terpuaskan di arsitektur yang revisi python3-nya berbeda. Cek dulu (ganti
`<pkg>-<version>_<revision>`):

```sh
cd void-packages/hostdir/binpkgs
for f in <pkg>-<version>_<revision>.*.xbps; do
  printf '%s: ' "$f"
  bsdtar -xOf "$f" props.plist | grep -A2 run_depends | tr -d '\n\t '
  echo
done
```

Kriteria `noarch` yang aman: tidak ada ELF terkompilasi **dan** tidak ada dependensi
dengan batas versi yang di-generate otomatis.

### `-A` memicu auto-bootstrap, dan pesannya berisi ERROR

```
=> ERROR: tpkg is not a bootstrap package and cannot be built without bootstrapping first.
=> binary bootstrapping for x86_64-musl in .../masterdir-x86_64-musl...
=> xbps-src: installing base-chroot...
```

Ini **bukan kegagalan**. `ensure_env` hanya menjamin clone, masterdir host, dan
flag restricted; masterdir arsitektur lain bisa belum ada (mis. `-s` melewati
target ARM karena qemu tidak tersedia, atau setup tidak dijalankan penuh). Begitu
`-A` menunjuk masterdir yang belum ada, `xbps-src` membuatnya di tengah build.
Buktinya adalah baris-baris sesudahnya yang tetap berjalan.

Biayanya terbatas: dari host `x86_64` glibc, 9 target hanya butuh **3 masterdir** —
`masterdir-x86_64` (native), `masterdir-x86_64-musl` (dipakai bersama oleh
`x86_64-musl`, `aarch64-musl`, `armv6l-musl`, `armv7l-musl`), dan `masterdir-i686`.

### Pruning hanya berjalan pada tag yang diproses

`-u` men-trigger `process.yml` dengan daftar tag yang tersentuh, bukan 9 tag. Versi
lama di tag lain bertahan sampai tag itu diproses. Untuk sapuan penuh:

```sh
gh workflow run process.yml -R T4n-Labs/repo-t4nos -f tags=all
```

Tag yang tidak berubah dilewati dengan cepat (`tidak ada yang perlu diproses`).

### Pemeriksaan yang tidak bisa dijalankan

`python3 -c "import yaml; yaml.safe_load(...)"` gagal dengan
`ModuleNotFoundError: No module named 'yaml'` di mesin dev. **Jangan hitung
sebagai lulus.** Cari nama paketnya dulu (`xbps-query -Rs pyyaml`), pasang, baru
jalankan. Alternatif tanpa dependensi — probe struktural, bukan parse penuh:

```sh
grep -nE '^  [a-z][a-z-]*:$' .github/workflows/process.yml   # job keys
grep -n $'\t' .github/workflows/process.yml                  # tabs, harus 0
gh api repos/T4n-Labs/repo-t4nos/actions/workflows --jq '.workflows[]|{name,path,state}'
```

Baris terakhir memvalidasi di sisi GitHub: kalau `process.yml` muncul dengan
`state: active`, GitHub berhasil mem-parsing-nya.

## 15. Testing (lokal dan CI)

Suite resmi ada di `tests/` dan dijalankan dengan satu perintah yang sama di laptop
dan di GitHub Actions:

```sh
bash tests/run.sh                  # semua suite (~ 20 detik)
bash tests/run.sh -v               # tampilkan setiap tes yang lulus
bash tests/run.sh vdev process_tag # hanya suite terpilih
bash tests/run.sh -l               # daftar suite
python3 tests/test_process_tag.py ProcessTag.test_prune_happens_after_all_uploads_invariant_4 -v   # satu tes
```

Kebutuhan: `bash` ≥ 4.4, `python3` ≥ 3.8 (hanya stdlib), `git`, `tar`, `awk` (mawk dan
gawk sama-sama didukung; runner CI Ubuntu memakai mawk). Tanpa `pip`, tanpa jaringan,
tanpa root, tanpa secret. Hanya Linux.

| Suite | Berkas | Yang diuji |
|---|---|---|
| `syntax` | `test_syntax.sh` | `bash -n`, `sh -n`, `ast.parse`, `setup.sh` bebas bashisme, tab di YAML |
| `runner` | `test_runner.py` | `run.sh`: cleanup `/tmp` (juga saat SIGTERM), exit code, token dihapus dari environment |
| `invariants` | `test_invariants.py` | Invarian `CLAUDE.md` §2 secara statis, fingerprint = public key, daftar 9 tag |
| `workflows` | `test_workflows.py` | Pin SHA, `permissions`, trigger, `persist-credentials`, isolasi `test.yml` |
| `docs` | `test_docs.py` | tautan relatif, paritas ID↔EN, contoh `-b` memakai template yang ada, skema JSON |
| `parser_parity` | `test_parser_parity.py` | Bash/awk ≡ Python, nilai harapan literal, anti-glob, resep tidak pernah dieksekusi |
| `gen_json` | `test_gen_json.py` | `version` dari `pkgver`, ukuran asset, `xbps` vs `template`, skema keluaran |
| `process_tag` | `test_process_tag.py` | `process-tag.sh` dengan stub `gh` / `xbps-*` |
| `vdev` | `test_vdev.sh` | `vdev/` terintegrasi dengan stub, dan `setup.sh` dalam sandbox |

Prinsip:

- **Stub, bukan sistem nyata.** `gh`, `xbps-uhelper`, `xbps-rindex`, `bsdtar`, `id`,
  `xbps-install` dan `xbps-src` dipalsukan lewat `PATH` di direktori sementara.
  `setup.sh` hanya pernah berjalan dengan `CONF_FILE` sementara; tidak ada yang menyentuh `/etc`.
- **Selalu bersih.** Semua berkas sementara berada di satu direktori yang dihapus oleh `trap`
  (EXIT/INT/TERM/HUP). Runner menghapus `GH_TOKEN`, `GITHUB_TOKEN` dan `SIGN_KEY` dari
  environment dan mengisolasi konfigurasi git. Tidak ada yang ditulis ke dalam repo
  (`PYTHONDONTWRITEBYTECODE=1`).
- **Tanpa biner di Git (Invarian 1).** Fixture `.xbps` dibuat saat tes berjalan
  (tar berisi `props.plist`) dan tidak pernah di-commit.
- **Resep hanya diparse (Invarian 3).** Tes memakai resep "beracun" (`$(touch …)`,
  backtick, `; touch …`) untuk membuktikan tidak ada yang dieksekusi.
- **FIX.sh tidak dieksekusi oleh tes.** Mekanisme trust/env/kegagalan diuji dengan
  FIX.sh sintetis di direktori sementara; FIX.sh milik repo sendiri hanya mendapat cek sintaks dan statis.
- **Setiap bug yang diperbaiki punya tes regresi**, dan efektivitas tes divalidasi dengan
  menyuntikkan kembali bug-bug itu (§12).

### CI: `.github/workflows/test.yml`

- **Terpisah** dari `process.yml` (yang memegang `SIGN_KEY`). Trigger: `pull_request`, `push`
  ke `main` (`paths` filter: `vdev/**`, `.github/workflows/**`, `setup.sh`,
  `pkg-template/**`, `tests/**`, `keys/**`, `vdocs/**`, `README*.md`, `.gitignore`), dan
  `workflow_dispatch`. Push ke branch lain tercakup lewat PR.
- `permissions: contents: read` saja; tanpa `secrets`, tanpa `environment`. Action dipin ke
  SHA yang sama dengan `process.yml`; `persist-credentials: false`; `timeout-minutes: 10`;
  `concurrency` membatalkan run lama pada ref yang sama. Satu-satunya perintah adalah
  `bash tests/run.sh -v`.
- `pull_request` dari fork aman: token read-only dan tanpa secret. **Jangan** beralih ke
  `pull_request_target` atau `workflow_run`; `test_invariants` akan gagal.
- **Pengecualian Invarian 9:** `test.yml` boleh memakai `push`/`pull_request`; `process.yml`
  boleh memakai `push` ke `main` (rekonsiliasi json; job `process` dilewati saat push),
  plus `workflow_dispatch` dan `schedule`. Berkas baru di `.github/workflows/` akan membuat
  `test_inv9_only_known_workflow_files` gagal sampai daftarnya diperbarui dengan sengaja.

### Menambah atau mengubah tes

- Mengubah parser (`template.sh` atau `gen-json.py`) → ubah keduanya dan tambahkan kasus ke
  `test_parser_parity.py`.
- Mengubah skema JSON → `test_gen_json.py` dan tabel §7 (dijaga oleh `test_docs.py`).
- Mengubah alur `process-tag.sh` → skenario di `test_process_tag.py`.
- Mengubah workflow → `test_workflows.py` / `test_invariants.py`.
- Jangan pernah melemahkan tes invarian untuk membuat perubahan lulus: perbaiki perubahannya,
  atau dapatkan persetujuan eksplisit dan amandemen `CLAUDE.md` dulu.
- `shellcheck` opsional: `T4N_SHELLCHECK=1 bash tests/run.sh syntax`.

### Batas cakupan

Tidak diuji otomatis: `DNS-check.sh` (butuh jaringan), isi
`vdev/worker/index.js` selain allowlist dan daftar tag, dan perilaku nyata `xbps-src`, `gh` dan
`xbps-rindex` — yang terakhir hanya terbukti dengan stub sampai ada run CI nyata
(§12).

---

**T4n Labs ◉ Gh0sT4n** — *Empowering the T4n Labs ecosystem.*