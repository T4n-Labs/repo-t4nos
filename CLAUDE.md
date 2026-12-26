# CLAUDE.md — Aturan Kerja Repositori T4n OS

Dokumen ini adalah kontrak kerja untuk siapa pun (manusia atau agent) yang
mengubah `repo-t4nos`. Baca bagian ini sebelum mengedit kode, template, workflow,
atau dokumentasi.

> **Sumber kebenaran adalah kode.** Jika dokumen dan implementasi berbeda,
> perbaiki dokumennya. Jika kode melanggar invarian di §2, perbaiki kodenya —
> jangan melemahkan tes atau invarian.

## 1. Gambaran Proyek

`repo-t4nos` menyediakan paket biner XBPS bertanda tangan untuk T4n OS dan Void
Linux, baik **glibc maupun musl**. Repositori ini hanya berisi:

- template paket di `pkg-template/<pkg>/template`;
- tool developer di `vdev/`;
- workflow CI di `.github/workflows/`;
- indeks paket di `json/<tag>/packages.json`;
- dokumentasi pengguna/developer di `vdocs/{EN,ID}/`;
- kunci publik di `keys/key.pem.pub`;
- skrip pemasangan pengguna di `setup.sh`.

Biner `.xbps`, `.xbps.sig2`, `<tag>-repodata`, dan kunci privat **tidak pernah**
masuk Git. Website pencarian adalah repositori terpisah (`repo-site`).

Sembilan tag rilis, identik dengan string arsitektur XBPS:

```text
x86_64  x86_64-musl
aarch64 aarch64-musl
armv6l  armv6l-musl
armv7l  armv7l-musl
i686
```

`i686-musl` tidak disediakan. Satu kunci publik menandatangani semua tag;
fingerprint resminya ada di `setup.sh` dan `README.md`/`README.ID.md`.

## 2. Sepuluh Invarian

Invarian berikut diperiksa oleh `tests/test_invariants.py` dan tidak boleh
dilanggar tanpa amendemen eksplisit. Jika perubahan tampaknya membutuhkan
pelanggaran, hentikan dan minta keputusan maintainer.

### Invarian 1 — Tidak ada biner atau kunci privat di Git

- `.xbps`, `.xbps.sig2`, `.sig2`, `*-repodata`, dan `key.pem` dilarang ada di
  tree.
- Satu-satunya material kunci yang boleh di-commit adalah `keys/key.pem.pub`.
- `.gitignore` wajib memblokir `*.xbps`, `*.xbps.sig2`, `*-repodata`, dan
  `key.pem`.
- Jangan pernah menulis material private key ke file, log, fixture, atau
  dokumentasi.

### Invarian 2 — Signing hanya di CI

- `vdev/` tidak boleh memanggil `xbps-rindex`, tidak menyentuh private key, dan
  tidak boleh memuat `SIGN_KEY`.
- `SIGN_KEY` hanya boleh muncul di job `process` pada `process.yml` dan di
  `process-tag.sh`.
- Job `process` memakai Environment `signing`; job lain tidak boleh memegang
  secret.
- Jangan menambahkan signing, upload `.sig2`, atau akses kunci ke tool lokal.
- `process-tag.sh` tidak boleh mencetak nilai `SIGN_KEY`.

### Invarian 3 — Template tidak pernah di-source atau dieksekusi

- Template berasal dari pihak ketiga dan hanya boleh dibaca dengan
  `grep`/`sed`/`awk`/regex.
- Jangan memakai `source`, `.`, atau `eval` pada template.
- Job `process` memakai `sparse-checkout: .github/workflows` dan tidak boleh
  membaca `pkg-template` atau `/template`.
- `FIX.sh` adalah satu-satunya kode kontributor yang dieksekusi, dan aturannya
  ada di §3.

### Invarian 4 — Upload repodata dan `.sig2` baru sebelum prune

Urutan operasi rilis tidak boleh dibalik:

1. verifikasi kandidat;
2. upload repodata + `.sig2` baru;
3. baru hapus asset lama/orphan.

Client tidak boleh pernah membaca indeks yang menunjuk file yang sudah hilang.
Jangan mengubah urutan `gh release upload` dan prune di `process-tag.sh`.

### Invarian 5 — Verifikasi isi paket lewat `props.plist`

`process-tag.sh` wajib memeriksa isi paket dengan `bsdtar -xOf ... props.plist`,
termasuk `architecture` dan `pkgver`. Nama asset saja tidak cukup; asset dengan
nama benar tetapi isi salah harus ditolak.

### Invarian 6 — Allowlist nama file identik di tiga tempat

Pola yang diizinkan adalah:

```text
^[A-Za-z0-9._+-]+$
```

Pola ini harus sama persis di:

- `vdev/src/common.sh` (`name_safe`);
- `.github/workflows/process-tag.sh`;
- `vdev/worker/index.js`.

Jangan menambahkan karakter baru hanya di satu tempat. Worker dan CI harus
menolak nama di luar allowlist yang sama.

### Invarian 7 — Perbandingan versi memakai `xbps-uhelper cmpver`

- Gunakan `xbps-uhelper getpkgname` untuk mengambil nama paket.
- Gunakan `xbps-uhelper cmpver` dengan kalibrasi dua probe
  (`2.0_1 1.0_1` dan `1.0_1 2.0_1`).
- Jangan mengganti perbandingan versi dengan `sort -V` atau regex versi
  buatan sendiri.

### Invarian 8 — Tidak ada edit release manual dari `vdev/`

- `vdev/` tidak boleh memakai `gh release edit`, `gh release delete`, atau
  `gh release delete-asset`.
- Upload dari `vdev/` hanya untuk file `*.xbps`; `.sig2` lokal tidak pernah
  di-upload.
- `process-tag.sh` yang menghapus/menandatangani asset; `vdev/` hanya mengunggah
  biner dan men-trigger CI.
- Jangan mengedit release dengan tangan. CI akan merekonsiliasi dan menimpa
  perubahan manual.

### Invarian 9 — Keamanan workflow

- `process.yml` hanya boleh memiliki trigger `workflow_dispatch`, `schedule`,
  dan `push` ke `main` (tanpa filter path) untuk merekonsiliasi `json/**`
  dengan `pkg-template/**`. Job `process` (pemegang `SIGN_KEY`) wajib dilewati
  pada event `push`. Jangan menambahkan `pull_request` ke `process.yml`.
- `test.yml` hanya boleh memiliki `pull_request`, `push` ke `main`, dan
  `workflow_dispatch`.
- `test.yml` wajib `permissions: contents: read`, tanpa `secrets`, tanpa
  `environment`, tanpa `contents: write`, tanpa `id-token`, dan tanpa
  `GITHUB_TOKEN`.
- Jangan memakai `pull_request_target`, `workflow_run`, `issue_comment`, atau
  `schedule` di `test.yml`.
- Daftar berkas workflow yang diizinkan saat ini:
  `gen-json.py`, `process-tag.sh`, `process.yml`, `test.yml`.
  Menambah/menghapus berkas workflow mengharuskan pembaruan
  `test_inv9_only_known_workflow_files`.

### Invarian 10 — Modul `vdev/src` bebas side effect saat di-source

Setiap modul di `vdev/src/*.sh` harus bisa di-source tanpa:

- mencetak output;
- mengubah direktori kerja;
- membuat/menghapus file;
- menjalankan perintah eksternal yang mengubah state.

Semua efek samping harus berada di fungsi yang dipanggil secara eksplisit,
bukan di level atas modul.

## 3. Alur Perubahan

### Template paket

- Satu direktori per paket: `pkg-template/<pkg>/template`.
- `pkgname` harus sama dengan nama direktori.
- `version` tanpa revisi. Contoh benar: `version=1.1.0` dan `revision=1`.
  Jangan menulis `version=1.1.0_1`.
- Naikkan `revision` untuk perubahan template saja; reset ke `1` saat naik
  versi upstream.
- `archs` mengikuti semantik `xbps-src`. `noarch` hanya aman untuk paket tanpa
  ELF dan tanpa dependensi dengan batas versi yang di-generate otomatis.
- **Status saat ini:** `pkg-template/tpkg/template` tidak menulis `archs`.
  Jangan mengklaim `tpkg` sudah `noarch`; jika ingin build sekali, tambahkan
  `archs=noarch` secara eksplisit dan uji dampaknya.
- Jangan menaruh `FIX.sh` di subdirektori; hanya di root paket.

### `FIX.sh`

`FIX.sh` opsional dan berjalan di host developer, bukan di CI:

- hanya dijalankan setelah hash-nya dipercaya (sha256, disimpan di
  `void-packages/.git/t4n-fix-trusted`);
- wajib idempoten;
- hanya boleh memutasi `FIX_MUTABLE` (`common/shlibs`);
- environment dengan nama `*TOKEN*`, `*SECRET*`, `*KEY*`, `*PASSWORD*` dibuang
  sebelum eksekusi;
- kegagalan hanya melewati paket tersebut, bukan seluruh build.

Jangan menambahkan referensi `FIX.sh` ke CI. CI tidak boleh membaca atau
menjalankannya.

### Parser dan JSON

Ada dua parser template yang harus berperilaku identik:

- Bash/awk: `vdev/src/template.sh`;
- Python: `.github/workflows/gen-json.py`.

Jika mengubah field, quoting, komentar, `archs`, atau ekspansi glob, ubah
keduanya dan tambahkan kasus di `tests/test_parser_parity.py`.

Skema `json/<tag>/packages.json` minimal memuat:

```text
name, version, revision, arch, archs, size, category,
desc, homepage, maintainer, distributor, license,
depends, makedepends, hostmakedepends
```

`category` bernilai `xbps` untuk biner yang ada di tag, atau `template` untuk
resep yang belum dibangun. Perubahan skema harus disertai perubahan
`gen-json.py`, `tests/test_gen_json.py`, dan dokumentasi developer.

### Dokumentasi

- Dokumen pengguna ada di `vdocs/{EN,ID}/USER.md`; dokumen developer di
  `vdocs/{EN,ID}/DEV.md`.
- Versi EN dan ID harus memiliki jumlah heading, blok kode, baris tabel, dan
  nomor bagian yang sama. `tests/test_docs.py` memeriksa paritas ini.
- Jangan memakai istilah internal di dokumen pengguna (mis. `masterdir`,
  `repodata`, `Worker`, `endpoint`, `proxy`, `JSON`, `CI`).
- Jika mengubah perilaku CLI, perbarui `vdocs/{EN,ID}/DEV.md`; jika mengubah
  `setup.sh`, perbarui `vdocs/{EN,ID}/USER.md`.
- Jangan menulis klaim yang belum diverifikasi sebagai fakta. Tandai
  "belum diverifikasi" bila perlu.

## 4. Perintah Developer

Tool utama: `vdev/tools.sh`. Semua logika ada di `vdev/src/*.sh`; file utama
hanya dispatcher tipis.

```sh
vdev/tools.sh -s                 # setup: clone + qemu/prep-cross + bootstrap 9 arch
vdev/tools.sh -pc                # siapkan qemu + cross-toolchain (idempoten)
vdev/tools.sh -dr                # diagnosa environment
vdev/tools.sh -sy                # git pull + salin template + FIX.sh
vdev/tools.sh -U                 # bootstrap-update semua masterdir yang ada
vdev/tools.sh -b <pkg>           # build
vdev/tools.sh -f <pkg>           # force rebuild
vdev/tools.sh -c                 # clean default + semua masterdir-*
vdev/tools.sh -z [-y]            # zap default + semua masterdir-*
vdev/tools.sh -rm [-y]           # hapus konfigurasi setup/prep-cross
vdev/tools.sh -u [pkg...]        # upload .xbps + trigger CI
vdev/tools.sh -r <pkg> [ver] [-y] # rollback
vdev/tools.sh --yank <pkg>:<ver_rev>[@arch]
vdev/tools.sh search <query>     # cari template
```

Aturan penting:

- `-s` menjalankan lima tahap; tanpa qemu, target ARM dilewati dan exit code 1.
- `-c` dan `-z` berlaku untuk masterdir default **dan** semua `masterdir-*`.
- `-b`/`-f` tidak selalu menjalankan setup penuh; `ensure_env` hanya memastikan
  clone, masterdir host, dan `XBPS_ALLOW_RESTRICTED=yes`.
- `-u` hanya mengunggah `*.xbps`; CI yang menandatangani.
- `-r` menerima paket/versi dan `-y`, bukan hanya mode interaktif.
- Jangan menjalankan perintah destruktif (`-z`, `-rm`) tanpa memahami dampaknya.

`setup.sh` adalah skrip pengguna, bukan tool maintainer:

```sh
sudo sh setup.sh              # pasang repository
sudo sh setup.sh update       # xbps-install -Su
sh setup.sh --help
```

`T4N_BASE` adalah override manual, **bukan fallback otomatis**. `CONF_FILE`
mengubah lokasi konfigurasi. `T4N_ASSUME_YES=1` melewati konfirmasi fingerprint
dan hanya boleh dipakai setelah fingerprint diverifikasi.

## 5. Testing dan CI

Runner resmi:

```sh
bash tests/run.sh                  # semua suite
bash tests/run.sh -v               # verbose
bash tests/run.sh -l               # daftar suite
bash tests/run.sh docs invariants  # suite tertentu
```

Suite saat ini: `syntax`, `runner`, `invariants`, `workflows`, `docs`,
`parser_parity`, `gen_json`, `process_tag`, `vdev`.

Kebutuhan: Linux, `bash` ≥ 4.4, `python3` ≥ 3.8 (stdlib saja), `git`, `tar`,
`awk`. Tanpa jaringan, tanpa root, tanpa secret. Tes memalsukan `gh`,
`xbps-*`, `bsdtar`, dan `id` lewat `PATH`.

Aturan tes:

- Jangan menulis ke repo. `PYTHONDONTWRITEBYTECODE=1` dan direktori sementara
  wajib dipakai; `trap` harus membersihkan `/tmp`.
- Jangan memakai jaringan, kredensial, atau sistem nyata.
- Setiap bug yang diperbaiki harus mendapat tes regresi.
- Jangan melemahkan assertion atau men-skip tes invarian untuk membuat
  perubahan lulus.
- Jika mengubah `process-tag.sh`, tambahkan skenario di
  `tests/test_process_tag.py`.
- Jika mengubah workflow, perbarui `tests/test_workflows.py` dan/atau
  `tests/test_invariants.py`.
- `shellcheck` opsional: `T4N_SHELLCHECK=1 bash tests/run.sh syntax`.

CI:

- `.github/workflows/process.yml` menjalankan 4 job (`prepare`, `process`,
  `json`, `commit`) untuk 9 tag. Hanya job `process` yang memegang `SIGN_KEY`.
- `.github/workflows/test.yml` menjalankan `bash tests/run.sh -v` dengan
  `contents: read`, tanpa secret, dan terpisah dari `process.yml`.
- Jangan menambahkan trigger `pull_request` ke `process.yml`; jangan
  menambahkan secret ke `test.yml`.

## 6. Konsistensi Lintas Berkas

Perubahan pada satu berkas sering mengharuskan perubahan di berkas lain.
Periksa daftar ini:

- **9 tag** harus muncul di `vdev/src/common.sh`, `process.yml`,
  `gen-json.py`, `vdev/worker/index.js`, dan `setup.sh`.
- **Fingerprint** di `setup.sh` harus sama dengan MD5 `keys/key.pem.pub`;
  nilai yang sama harus ada di README dan dokumen pengguna.
- **Allowlist** nama file harus sama di tiga tempat (Invarian 6).
- **Skema JSON** harus sinkron antara `gen-json.py`, `test_gen_json.py`, dan
  dokumentasi developer.
- **Perilaku CLI** harus sinkron antara `vdev/tools.sh`, `vdev/src/*.sh`, dan
  `vdocs/{EN,ID}/DEV.md`.
- **Perilaku `setup.sh`** harus sinkron dengan `vdocs/{EN,ID}/USER.md`.
- **Dokumentasi EN/ID** harus memiliki struktur yang sama; jangan hanya
  memperbarui satu bahasa.
- **Daftar workflow** harus tetap persis empat berkas yang dikenal CI.

## 7. Keamanan

- Jangan pernah menulis, mencetak, atau meng-commit private key, token, atau
  `SIGN_KEY`.
- Jangan menambahkan `pull_request_target`, `workflow_run`, atau secret ke
  workflow test.
- Jangan mengeksekusi template. Template adalah data, bukan kode.
- Jangan menambahkan akses tulis ke job yang tidak membutuhkannya.
- Perlakukan `FIX.sh` seperti kode yang akan berjalan di host: tinjau sebelum
  mempercayainya.
- Jangan mengunggah `.sig2` lokal atau mengedit release secara manual.
- Jangan menambahkan dependensi jaringan ke suite tes.

## 8. Konvensi Kode dan Dokumen

- Skrip Bash: `set -euo pipefail` untuk tool; `setup.sh` tetap POSIX `sh`
  (tanpa bashisme).
- Fungsi dan variabel Bash memakai `snake_case`; konstanta lingkungan memakai
  `T4N_*`.
- Nama paket harus aman: cocok `^[A-Za-z0-9._+-]+$` dan tidak diawali `.` atau
  `-`. Gunakan `pkg_safe` untuk validasi.
- Jangan menaruh logika baru di `vdev/tools.sh`; taruh di modul `vdev/src/`.
- Jangan menambah side effect di level atas modul `vdev/src`.
- Gunakan `info`/`ok`/`warn`/`err`/`die` dari `common.sh` untuk pesan CLI.
- Komentar dan dokumen utama memakai Bahasa Indonesia; dokumen pengguna
  tersedia dalam EN dan ID.
- Jangan meng-commit `void-packages/`, `work/`, `_site/`, log, `__pycache__`,
  atau artefak build.

## 9. Checklist Sebelum Selesai

- [ ] Perubahan tidak melanggar Invarian 1–10.
- [ ] `bash tests/run.sh` lulus (atau suite terkait lulus dan alasannya jelas).
- [ ] Tes regresi ditambahkan untuk bug yang diperbaiki.
- [ ] Dokumentasi EN/ID diperbarui jika perilaku berubah.
- [ ] Tidak ada secret, biner, atau kunci privat yang masuk tree.
- [ ] Tidak ada perubahan tak terkait di luar scope.
- [ ] `git diff --check` bersih.

Jika ragu antara “memperbaiki tes” dan “memperbaiki kode”, ingat: invarian dan
perilaku yang benar adalah kontrak. Perbaiki penyebabnya, bukan gejalanya.
