# T4n OS Developer Tooling (`vdev`)

The `vdev/` directory contains the internal tooling and scripts used by developers and maintainers to manage the **T4n OS** repository (`repo-t4nos`). 

Everything from environment setup, cross-compilation, release signing, to domain maintenance is handled through the main entry point: `tools.sh`.

## 📂 Directory Structure

```text
vdev/
├── DNS-check.sh          # Health check for domain & Cloudflare Worker (read-only)
├── src/                  # Core logic modules (sourced by tools.sh)
│   ├── build.sh          # Interactive menus & compilation process
│   ├── common.sh         # Constants, paths, logging, guards, and UI helpers
│   ├── env.sh            # void-packages setup, QEMU, masterdirs, and FIX.sh runner
│   ├── git.sh            # Push/PR offers after upload
│   ├── rollback.sh       # Downgrade/rollback and release yank features
│   ├── search.sh         # Package template search
│   ├── template.sh       # Template file parser (Bash/awk)
│   └── upload.sh         # Upload binaries to GitHub Releases + trigger CI
├── tools.sh              # Thin dispatcher entry point
└── worker/
    └── index.js          # Cloudflare Worker (reverse proxy for repo.t4nlabs.web.id)
```

---

## 🚀 Prerequisites

Before running this tooling, ensure your system (Void Linux / T4n OS) has:
- `git`, `gh` (authenticated GitHub CLI)
- `curl`, `jq`
- Write access to the `T4n-Labs/repo-t4nos` repository (if you intend to upload/rollback releases).

---

## 🛠️ Usage

All commands are executed via `./tools.sh` (or `./vdev/tools.sh` from the repository root).

### 1. Environment & Setup
| Command | Description |
|---------|-------------|
| `./tools.sh -s` | **Setup**: Clone `void-packages`, bootstrap 9 masterdirs, install QEMU, and cross-toolchains. |
| `./tools.sh -sy` | **Sync**: Pull latest `void-packages` and sync templates from `pkg-template/`. |
| `./tools.sh -U` | **Update**: Run `bootstrap-update` on all existing masterdirs. |
| `./tools.sh -pc` | **Prep-Cross**: Specifically set up QEMU and cross-toolchains. |
| `./tools.sh -dr` | **Doctor**: Diagnose environment (QEMU, cross-toolchains, masterdirs) without building. |
| `./tools.sh -c` | **Clean**: Clean build artifacts across all masterdirs. |
| `./tools.sh -z [-y]` | **Zap**: Delete the host masterdir (re-bootstrap from scratch). |
| `./tools.sh -rm [-y]` | **Remove**: Completely remove setup configurations (QEMU, services, `void-packages`). |

### 2. Compilation (Build)
| Command | Description |
|---------|-------------|
| `./tools.sh -b [pkg] [-a arch]` | **Build**: Compile packages. Runs interactively if no arguments are provided. |
| `./tools.sh -f [pkg] [-a arch]` | **Force Build**: Same as `-b`, but forces a rebuild (`xbps-src -f`). |

*Example:* `./tools.sh -b radare2 -a all` (Builds radare2 for all 9 architectures).

### 3. Release (Upload & Rollback)
| Command | Description |
|---------|-------------|
| `./tools.sh -u [pkg]` | **Upload**: Upload `.xbps` binaries to GitHub Releases. Prompts with a version picker menu if multiple versions exist in `binpkgs`. |
| `./tools.sh -r [pkg]` | **Rollback**: Revert the release to a previous stable version (interactive). |
| `./tools.sh --yank <pkg>:<ver>[@arch]` | **Yank**: Remove a specific version from releases without changing the template. |

### 4. Utilities
| Command | Description |
|---------|-------------|
| `./tools.sh search <query>` | Search templates by package name or description. |
| `bash DNS-check.sh` | Test DNS, TLS, and Cloudflare Worker reverse proxy behavior. |

---

## 🔒 Security & FIX.sh

1. **FIX.sh (Per-Package Hook)**: If a template includes a `FIX.sh`, it will be executed **on your host machine** (not inside the `xbps-src` chroot). Therefore, `vdev` requires SHA256-based trust confirmation before executing it. Always review the `FIX.sh` code before answering `y`.
2. **Private Keys**: `vdev/` **never** touches the private key. Signing (`SIGN_SECRET`) only happens in GitHub Actions (`.github/workflows/process.yml`).
3. **Safe UI**: All interactive menus are equipped with a `SIGINT` trap (Ctrl+C) to prevent `read: Input/output error` from leaking to the terminal.

---

## 🧩 Module Details (`src/`)

- **`common.sh`**: Defines colors, loggers (`info`, `warn`, `err`), architecture detection, and grid pager UI functions.
- **`template.sh`**: `awk`-based parser for `pkg-template/`. Handles `archs` semantics (`noarch`, `*`, `~`).
- **`env.sh`**: The core of `-s`, `-sy`, `-dr`. Contains `fix_run` (executes `FIX.sh`) and `_ensure_qemu` logic.
- **`build.sh`**: Contains `menu_pkg`, `menu_arch`, and the `_build_impl` loop (used by `-b` and `-f`).
- **`upload.sh`**: Filters `.xbps` files matching the template, prevents local `.sig2` uploads, and triggers `gh workflow run`.
- **`rollback.sh`**: Complex logic for calculating versions (using `xbps-uhelper cmpver`), selecting arches, and sending the `yank` parameter to CI.
- **`worker/index.js`**: Cloudflare Worker code that proxies requests from `repo.t4nlabs.web.id` to GitHub Releases (supports HTTP Range for partial downloads).

---

**T4n Labs ◉ Gh0sT4n** — *Built for the community, by the community.*