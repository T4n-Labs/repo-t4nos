# T4n OS Developer Tooling (`vdev`)

Direktori `vdev/` berisi kumpulan skrip dan *tooling* internal yang digunakan oleh developer dan maintainer untuk mengelola repositori **T4n OS** (`repo-t4nos`). 

Semua proses mulai dari *setup* environment, kompilasi lintas arsitektur (*cross-compile*), penandatanganan rilis, hingga pemeliharaan domain dilakukan melalui *entry point* utama: `tools.sh`.

## 📂 Struktur Direktori

```text
vdev/
├── DNS-check.sh          # Uji kesehatan domain & Cloudflare Worker (read-only)
├── src/                  # Modul logika utama (di-source oleh tools.sh)
│   ├── build.sh          # Menu interaktif & proses kompilasi
│   ├── common.sh         # Konstanta, path, logging, guard, dan helper UI
│   ├── env.sh            # Setup void-packages, QEMU, masterdir, dan FIX.sh runner
│   ├── git.sh            # Tawaran push/PR setelah upload
│   ├── rollback.sh       # Fitur downgrade/rollback dan yank versi rilis
│   ├── search.sh         # Pencarian template paket
│   ├── template.sh       # Parser file template (Bash/awk)
│   └── upload.sh         # Upload biner ke GitHub Releases + trigger CI
├── tools.sh              # Entry point (dispatcher tipis)
└── worker/
    └── index.js          # Cloudflare Worker (reverse proxy repo.t4nlabs.web.id)
```

---

## 🚀 Prasyarat

Sebelum menjalankan *tooling* ini, pastikan sistem Anda (Void Linux / T4n OS) memiliki:
- `git`, `gh` (GitHub CLI yang sudah terautentikasi)
- `curl`, `jq`
- Akses tulis (*Write access*) ke repositori `T4n-Labs/repo-t4nos` (jika ingin melakukan upload/rollback).

---

## 🛠️ Cara Penggunaan

Semua perintah dijalankan melalui `./tools.sh` (atau `./vdev/tools.sh` dari root repositori).

### 1. Environment & Setup
| Perintah | Deskripsi |
|----------|-----------|
| `./tools.sh -s` | **Setup Penuh**: Clone `void-packages`, bootstrap 9 masterdir, pasang QEMU, dan cross-toolchain. |
| `./tools.sh -sy` | **Sync**: Tarik `void-packages` terbaru dan salin template dari `pkg-template/`. |
| `./tools.sh -U` | **Update**: Jalankan `bootstrap-update` di semua masterdir. |
| `./tools.sh -pc` | **Prep-Cross**: Khusus menyiapkan QEMU dan cross-toolchain. |
| `./tools.sh -dr` | **Doctor**: Diagnosa environment (QEMU, cross-toolchain, masterdir) tanpa melakukan build. |
| `./tools.sh -c` | **Clean**: Bersihkan *build artifacts* di semua masterdir. |
| `./tools.sh -z [-y]` | **Zap**: Hapus masterdir host (bootstrap ulang dari nol). |
| `./tools.sh -rm [-y]` | **Remove**: Hapus total konfigurasi setup (QEMU, service, `void-packages`). |

### 2. Kompilasi (Build)
| Perintah | Deskripsi |
|----------|-----------|
| `./tools.sh -b [pkg] [-a arch]` | **Build**: Kompilasi paket. Jika tanpa argumen, akan muncul menu interaktif. |
| `./tools.sh -f [pkg] [-a arch]` | **Force Build**: Sama seperti `-b`, tapi memaksa *rebuild* (`xbps-src -f`). |

*Contoh:* `./tools.sh -b radare2 -a all` (Build radare2 untuk 9 arsitektur).

### 3. Rilis (Upload & Rollback)
| Perintah | Deskripsi |
|----------|-----------|
| `./tools.sh -u [pkg]` | **Upload**: Upload biner `.xbps` ke GitHub Releases. Jika ada >1 versi, akan muncul menu pemilihan versi. |
| `./tools.sh -r [pkg]` | **Rollback**: Mundurkan versi rilis ke versi stabil sebelumnya (interaktif). |
| `./tools.sh --yank <pkg>:<ver>[@arch]` | **Yank**: Hapus versi spesifik dari rilis tanpa mengubah template. |

### 4. Utilitas
| Perintah | Deskripsi |
|----------|-----------|
| `./tools.sh search <query>` | Cari template berdasarkan nama paket atau deskripsi. |
| `bash DNS-check.sh` | Uji DNS, TLS, dan perilaku *reverse proxy* Cloudflare Worker. |

---

## 🔒 Keamanan & FIX.sh

1. **FIX.sh (Hook Per-Paket)**: Jika sebuah template memiliki `FIX.sh`, skrip tersebut akan dijalankan **di host Anda** (bukan di dalam *chroot*). Karena itu, `vdev` akan meminta konfirmasi kepercayaan berbasis SHA256 sebelum mengeksekusinya. Tinjau kode `FIX.sh` sebelum menjawab `y`.
2. **Kunci Privat**: `vdev/` **tidak pernah** menyentuh *private key*. Penandatanganan (`SIGN_SECRET`) hanya terjadi di GitHub Actions (`.github/workflows/process.yml`).
3. **Safe UI**: Semua menu interaktif dilengkapi *trap* `SIGINT` (Ctrl+C) agar tidak memicu `read: Input/output error`.

---

## 🧩 Detail Modul (`src/`)

- **`common.sh`**: Mendefinisikan warna, logger (`info`, `warn`, `err`), deteksi arsitektur, dan fungsi *grid pager* untuk UI.
- **`template.sh`**: Parser `awk` yang membaca `pkg-template/`. Menangani semantik `archs` (`noarch`, `*`, `~`).
- **`env.sh`**: Inti dari `-s`, `-sy`, `-dr`. Berisi logika `fix_run` (eksekusi `FIX.sh`) dan `_ensure_qemu`.
- **`build.sh`**: Berisi `menu_pkg`, `menu_arch`, dan loop `_build_impl` (digunakan oleh `-b` dan `-f`).
- **`upload.sh`**: Filter file `.xbps` yang cocok dengan template, cegah upload `.sig2` lokal, dan pemicu `gh workflow run`.
- **`rollback.sh`**: Logika kompleks untuk menghitung versi (menggunakan `xbps-uhelper cmpver`), memilih arch, dan mengirim parameter `yank` ke CI.
- **`worker/index.js`**: Kode Cloudflare Worker yang mem-proxy request dari `repo.t4nlabs.web.id` ke GitHub Releases (mendukung HTTP Range untuk unduhan parsial).

---

**T4n Labs ◉ Gh0sT4n** — *Built for the community, by the community.*