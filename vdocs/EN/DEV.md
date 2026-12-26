# T4n OS Repository — Developer & Maintainer Guide

Infrastructure for `repo-t4nos`: one GitHub repository for glibc and musl,
binaries on GitHub Releases, index in `json/`, everything automated by CI.
This repository produces binary packages only. The website lives in a separate
repository (`repo-site`).

> Source of truth is the code. Where this document and the code disagree, the
> code wins and the document is fixed. Items not proven by command output are
> marked "unverified". Status snapshot: 6 December 2026 (§12); GitHub/Cloudflare/website claims date from 22–24 November and were not re-verified.

## 1. Golden Rules

1. **Binaries never enter git.** `.xbps`, `.xbps.sig2`, `<tag>-repodata` live on
   GitHub Releases. Git holds templates, scripts, docs, `json/`, `keys/key.pem.pub`.
2. **Signing happens only in CI**, in the `process` job, using `SIGN_KEY` from
   Environment `signing`. It never touches a developer machine. `vdev/` contains
   no `xbps-rindex` call and no key access.
3. **Never edit releases by hand.** CI reconciles fully: old versions pruned,
   orphaned index entries rebuilt. Manual edits get overwritten.
4. **Plan first, delete last.** New repodata + `.sig2` are uploaded before old
   assets are removed, so a client never reads an index pointing at a missing file.
5. **Templates are never `source`d.** They come from third parties. Parse with
   `grep`/`sed`/`regex`. The secret-holding job must not read templates at all —
   that is why it uses `sparse-checkout: .github/workflows`.

## 2. Layout

```
repo-t4nos/
├── .github/workflows/
│   ├── process.yml             # production workflow (4 jobs; HOLDS SECRET)
│   ├── process-tag.sh          # per-tag: inventory → verify → sign → prune (HOLDS SECRET)
│   ├── gen-json.py             # per-tag: repodata + template → packages.json
│   └── test.yml                # TEST workflow (contents: read, no secrets) → tests/run.sh
├── json/<tag>/packages.json    # ×9, committed back by CI
├── keys/key.pem.pub            # the only public key file
├── pkg-template/<pkg>/template # one folder per package
├── vdev/
│   ├── tools.sh                # thin dispatcher
│   ├── DNS-check.sh            # read-only domain/Worker test (§13)
│   ├── worker/index.js         # Cloudflare Worker `t4n-repo` (managed by the Founder)
│   └── src/
│       ├── common.sh           # paths, constants, logging, guards, grid UI
│       ├── template.sh         # template parser + archs expansion
│       ├── env.sh              # setup, sync, xbps-src flags
│       ├── build.sh            # package/architecture menus + build
│       ├── upload.sh           # release upload + arch/version menus + CI trigger
│       ├── rollback.sh         # rollback + yank (interactive menus)
│       ├── git.sh              # push (rebase + retry) / pull-request offer
│       ├── list.sh             # local build status (`tools -l`)
│       └── search.sh           # `tools search <query>`
├── tests/                      # official test suite: `bash tests/run.sh` (§15)
│   ├── run.sh                  # runner for local + CI; trap cleans /tmp
│   ├── lib.sh · t4n_testlib.py # shared helpers (bash / python)
│   ├── test_syntax.sh          # bash -n, sh -n, ast.parse, bashisms, YAML tabs
│   ├── test_runner.py          # run.sh behaviour: cleanup (also on SIGTERM), exit codes
│   ├── test_invariants.py      # CLAUDE.md §2 invariants (static)
│   ├── test_workflows.py       # SHA pins, permissions, workflow triggers
│   ├── test_docs.py            # links, ID↔EN parity, in sync with code
│   ├── test_parser_parity.py   # Bash/awk ≡ Python (fields, archs, anti-glob)
│   ├── test_gen_json.py        # gen-json.py (version, size, xbps vs template)
│   ├── test_process_tag.py     # process-tag.sh via stub gh / xbps-*
│   └── test_vdev.sh            # vdev/ + setup.sh (sandbox)
├── vdocs/{EN,ID}/{DEV,USER}.md
├── setup.sh                    # end-user one-liner
├── CONTRIBUTING.md / CONTRIBUTING.ID.md   # planned, not present yet
└── README.md / README.ID.md
```

Only `*.yml` in `.github/workflows/` (`process.yml`, `test.yml`) is parsed as a workflow. The `.sh` and `.py`
files there are plain helpers. They live there because the `process` job uses
`sparse-checkout: .github/workflows`, so contributor templates are never checked
out into the secret-holding job — the script it calls must therefore live inside
that directory.

### Release tags (9)

`x86_64` · `x86_64-musl` · `aarch64` · `aarch64-musl` · `armv6l` · `armv6l-musl` ·
`armv7l` · `armv7l-musl` · `i686`

Tag names equal XBPS architecture strings, so `xbps-uhelper arch` maps directly
to a tag with no lookup table. `i686-musl` is not provided.

### URLs

| Purpose | URL |
|---|---|
| Website (repo-site) | `https://repo-web.t4nlabs.web.id/` |
| XBPS endpoint | `https://repo.t4nlabs.web.id/<tag>` |
| Asset storage | `https://github.com/T4n-Labs/repo-t4nos/releases/download/<tag>` |

The XBPS endpoint is a reverse proxy (Cloudflare Worker `t4n-repo`) in front of
the release assets: `/<tag>/<file>` is forwarded to
`releases/download/<tag>/<file>`. GitHub Pages cannot do this, so the domain must
live in a Cloudflare zone. The Worker serves only the 9 tags and file names
matching `[A-Za-z0-9._+-]`; everything else gets 404. Only the Founder manages
the domain and Worker. The Worker proxies (streams bytes, supports Range), it
does not redirect file requests — verified by `DNS-check.sh` (§13).

## 3. Prerequisites

- Void Linux or T4n OS (or a `ghcr.io/void-linux/void-{glibc,musl}-full` container)
- `git`, `gh` (authenticated)
- `xbps-src` — fetched automatically by `vdev/tools.sh -s`
- **Write access** to `T4n-Labs/repo-t4nos` for uploading assets and triggering
  `workflow_dispatch`. Contributors with `Read` access work through fork + PR.

## 4. `archs` Semantics

Glob matching, identical to `xbps-src`.

| Value | Result |
|---|---|
| unset / empty | all 9 tags |
| `noarch` | all 9 tags; built once, fanned out |
| `x86_64` | glibc x86_64 only |
| `x86_64*` | `x86_64` **and** `x86_64-musl` |
| `x86_64* aarch64` | `x86_64`, `x86_64-musl`, `aarch64` |
| `~i686` | all tags except `i686` |
| `x86_64* ~x86_64-musl` | `x86_64` only |
| `all` | all 9 tags (same as `*`) |
| `all ~i686` | all tags except `i686` |
| `~~i686` | same as `~i686` (the number of `~` is not distinguished) |

⚠️ A C package not musl-ready must list architectures explicitly; `*` makes CI
attempt a musl build and fail.

⚠️ **`noarch` is not a blanket rule.** It is safe only when the package has no
compiled ELF **and** no dependency with an auto-generated version bound. Classic
example: a Python package with `build_style=python3-pep517` (e.g. `letx`, whose
template is still in `pkg-template/` in this snapshot) can carry
`run_depends: python3>=3.14.0_1<3.15.0_1`, generated from the build host; making it
`noarch` bakes one host-derived bound that may be unsatisfiable on other
architectures. See §14.

**Parser contract.** There are two template parsers — Bash/awk
(`vdev/src/template.sh`) and Python (`.github/workflows/gen-json.py`) — and they
**must behave identically**; change both together:

- Field: the first line matching `^[ \t]*KEY=`. `#` starts a comment only outside
  quotes **and** at the start of the value / after a space or tab (`"https://x/#a"`
  and `"A # B"` are safe). Backslash escapes the next character (except inside single
  quotes). If a quote is still open at the end of the line, the value continues on
  the next line(s), joined with a space, until the quote closes or the next line is
  another `KEY=` assignment. Then trim space/tab/CR and strip **one** wrapping pair
  of quotes.
- `archs`: comma = space; empty or `noarch` (alone) = all tags; token `all` = `*`;
  a token with one or more leading `~` = negation; glob patterns (`*`, `?`, `[..]`)
  are never globbed against the working directory; no positive token = all tags.

Verify expansion without bootstrapping anything (`template.sh` defines functions
only, no `--selftest` mode):

```sh
bash -c '. vdev/src/common.sh; . vdev/src/template.sh; expand_archs "x86_64* ~x86_64-musl"'
# → x86_64
```

## 5. Creating a Package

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

Conventions:

- `version` **without** the revision. Correct: `version=1.1.0 revision=1`.
  Wrong: `version=1.1.0_1`.
- Bump `revision` for template-only changes; reset to `1` on a new upstream version.
- `distributor` identifies who packaged it (Let-X will fill it for third-party templates).
- Package names must stay inside `[A-Za-z0-9._+-]` and must not start with `.` or `-`
  (`pkg_safe`; `-b`, `-u` and `-sy` reject them with an error, not just a warning). See §9.
- The trailing `# depends="sudo"` line is only a comment; the parser reads `KEY=`
  lines only (optionally indented) at the start of a line.
- `tpkg` is pure shell with unversioned `depends="xbps"`, so it is a **good fit** for
  `archs=noarch` (one build, fanned out to every tag). The template currently does
  **not** declare `archs`, so `-b tpkg` follows all 9 tags and triggers cross-compilers;
  add `archs=noarch` if you want a single build.

## 6. Developer Workflow

`vdev/tools.sh` is a thin dispatcher; all logic lives in `vdev/src/*.sh`. Those
modules define functions only — sourcing them has no side effects, so CI and
Let-X can reuse them safely.

```sh
vdev/tools.sh -s              # 5-stage setup: clone, qemu/prep-cross, bootstrap 9 arch
vdev/tools.sh -pc             # prepare qemu + cross-toolchain (idempotent)
vdev/tools.sh -dr             # diagnose qemu, cross-toolchain, masterdirs, repo config
vdev/tools.sh -sy             # git pull + copy new/changed templates (+ run FIX.sh)
vdev/tools.sh -U              # bootstrap-update every existing masterdir
vdev/tools.sh -b <pkg>        # build
vdev/tools.sh -f <pkg>        # force rebuild (xbps-src -f)
vdev/tools.sh -c              # xbps-src clean: default + every masterdir-*
vdev/tools.sh -z [-y]         # xbps-src zap: default + every masterdir-* (asks to confirm)
vdev/tools.sh -rm [-y]        # remove setup/prep-cross configuration (interactive)
vdev/tools.sh -u [pkg...] [-a arch...|all] # upload + trigger CI, then offer push/PR
vdev/tools.sh -l [-v] [pkg...] # local build status: binary vs template
vdev/tools.sh -r <pkg> [ver] [-y] # roll back to a previous stable version
vdev/tools.sh --yank <pkg>:<ver_rev>[@arch] # remove specific version from release
vdev/tools.sh search <query>  # search templates by name/description
```

`search` reads `pkgname` and `short_desc` from every template (substring,
case-insensitive) and prints version, revision, homepage, maintainer,
distributor, and the template path. `-rm` is destructive: it can remove the
`t4n-binfmt` runit service, the `binfmt_misc` mount, QEMU user-mode packages,
and the `void-packages` clone; without `-y` it asks which components to remove.

### Build

```sh
vdev/tools.sh -b                          # interactive
vdev/tools.sh -b tpkg zvc                 # several packages
vdev/tools.sh -b tpkg   -a aarch64       # one architecture
vdev/tools.sh -b tpkg   -a all           # all supported
vdev/tools.sh -b tpkg   -a x86_64 i686   # several
vdev/tools.sh -b zvc    -a 'x86_64*'     # glibc + musl x86_64
```

Requested architectures are intersected with the template's `archs`; the
intersection is printed before building. `noarch` packages build once, on the
first selected target.

### Local build status (`-l`)

```sh
vdev/tools.sh -l              # every template
vdev/tools.sh -l tpkg zvc     # selected packages
vdev/tools.sh -l -v           # per-arch detail
```

`-l` / `--list` reads only `void-packages/hostdir/binpkgs` — it is fully offline
and never calls the GitHub API. Each template gets one status:

| Status | Meaning |
|---|---|
| `binary` | every supported arch has a local `.xbps` |
| `partial` | some supported archs are built, some are not |
| `template` | no local binary yet |
| `no-arch` | the template supports no architecture |

`-v` / `--verbose` prints the supported arch list plus which archs are already
built and which are still missing. A `noarch` binary counts as covering every
supported arch.

### Setup, prep-cross, doctor, update, force, clean, zap, remove

- **`-s` / `--setup`**: five stages: (1) bootstrap the host, (2) enable
  `XBPS_ALLOW_RESTRICTED=yes` in `void-packages/etc/conf`, (3) prep-cross
  (`_ensure_qemu`, `cross-vpkg-dummy`, and an optional cross-toolchain;
  `T4N_YES=1` skips the prompt), (4) bootstrap the other 8 architectures,
  (5) summary. Valid masterdirs are skipped; partial ones are deleted and
  rebuilt. Without qemu, ARM targets are skipped and the exit code is **1**;
  other architecture failures also exit 1 (the remaining ones are still built).
- **`-pc` / `--prep-cross`**: ensures qemu-user is active, builds
  `cross-vpkg-dummy`, verifies cross-toolchains in the host repo, then builds
  the missing ones. Idempotent; requires `--setup` first.
- **`-dr` / `--doctor`**: read-only diagnosis of `xbps-src`, qemu/binfmt,
  cross-toolchains (host repo and `hostdir/binpkgs`), the status of all 9
  masterdirs, repo config in the host masterdir, and `cross-vpkg-dummy`.
  Requires `--setup` first.
- **`-b` / `-f` do not run the full setup.** `ensure_env` only calls `cmd_setup` when the clone,
  the host masterdir or the restricted flag is missing; masterdirs of other architectures are
  created by `xbps-src` when `-A` is used (§14). A failing setup is only a warning.
- **`-U` / `--update`**: `xbps-src -A <arch> bootstrap-update` for every existing masterdir; exit 1 if any
  failed or no masterdir exists.
- **`-f` / `--force`**: exactly like `-b` but with `xbps-src -f`. Both share one implementation
  (`_build_impl`), so validation and behaviour cannot drift apart.
- **`-c` / `--clean`**: runs `xbps-src clean` for the default masterdir, then
  `xbps-src -A <arch> clean` for every existing `masterdir-*` (the host is skipped
  because the default call already covered it). Exits 1 if any clean fails.
- **`-z` / `--zap` `[-y]`**: runs `xbps-src zap` for the default masterdir, then
  `-A <arch> zap` for every other existing `masterdir-*`. All masterdirs are deleted;
  re-bootstrapping is slow, so it asks first (empty stdin = no). `-y` skips the question.
- **`-rm` / `--remove` `[-y]`**: removes components created by setup/prep-cross:
  the `t4n-binfmt` runit service, the `binfmt_misc` mount, QEMU user-mode packages,
  and/or the `void-packages` clone (including `masterdir-*` and `hostdir`). Without
  `-y` it asks which components to remove; `-y` selects all. If a system `qemu`
  package is installed, QEMU removal still asks for separate confirmation.

### Rollback & Yank

```sh
vdev/tools.sh -r <pkg> [version_revision] [-y] # non-interactive rollback
vdev/tools.sh -r          # interactive rollback (choose package, version, arch)
vdev/tools.sh --yank <pkg>:<ver_rev>[@arch] # remove a specific version from the release
```

*   **`-r` / `--rollback`**: Rolls the release back to a previous stable version. Flow: choose the package/target version (arguments or menus) -> choose arches (menu, or every supported arch with `-y`) -> build anything missing -> upload -> trigger CI with `yank` to automatically remove higher versions. `[version_revision]` defaults to `_1`; `-y` also skips confirmation. `T4N_ROLLBACK_ARCHS` can restrict which arches are uploaded during a rollback.
*   **`--yank`**: Removes a specific version from the release without changing the template. Useful if a release is broken. Format: `tpkg:1.1.0_2` (all arches) or `tpkg:1.1.0_2@x86_64` (specific arch).
*   **Version & arch pickers (`-u`)**: When uploading (`-u`), if there are multiple `.xbps` versions in `hostdir/binpkgs`, the tool presents a grid menu to select exactly which version to upload. It then offers an arch menu limited to archs whose local binary exists; `[N] all` selects every available arch, and empty input defaults to all. `-a`/`--arch` supplies archs directly and `-a all` skips the arch menu. `T4N_UPLOAD_VERSION=<version_revision>` skips the version menu; `T4N_SKIP_CI_TRIGGER=1` uploads without triggering CI.

### FIX.sh (per-package hook)

An optional `pkg-template/<pkg>/FIX.sh` runs **on the host** after the template is copied to
`srcpkgs/<pkg>` and before `xbps-src pkg`: on `-b`/`-f` (phase `build`) and on `-sy` (phase
`sync`, for every package that has one). CWD = `void-packages/srcpkgs/<pkg>`; variables:
`T4N_PKG`, `T4N_VERSION`, `T4N_REVISION`, `T4N_PHASE`, `T4N_VP`, `T4N_TPL`, `T4N_REPO`,
`T4N_HOST_ARCH`. Must be **idempotent**. Example: `pkg-template/radare2/FIX.sh` registers the
SONAMEs in `common/shlibs` (the `pre-pkg/99-pkglint` hook rejects the build otherwise).

- **Files it may mutate:** `FIX_MUTABLE` (`common/shlibs`). `-sy` restores it to upstream before
  `git pull`, then re-applies every FIX.sh. The diff is saved first in
  `void-packages/.git/t4n-fix-backup-*.patch` (it may hold your own manual edits).
- **Security:** FIX.sh is written by contributors but runs directly on the host (not in the
  `xbps-src` chroot, and never in CI). It therefore only runs when its **sha256 is trusted**:
  asked once per content (`void-packages/.git/t4n-fix-trusted`), changed content → asked again,
  no terminal = not trusted. `T4N_TRUST_FIX=1` skips the question (not persisted). Environment
  variables named `*TOKEN*`, `*SECRET*`, `*KEY*`, `*PASSWORD*` are removed before FIX.sh runs.
  Refused or failing → that package is skipped (exit 1), others continue. **Review FIX.sh in a
  PR like code**, not like data.
- CI never reads or runs FIX.sh, and the tests do not execute the repo's own FIX.sh (they only
  check syntax; the mechanism is tested with synthetic FIX.sh files).

### Flag selection (`src/env.sh: flags_for`) — fixed and verified 24 Nov 2026

`-A` = masterdir/host, `-a` = cross target. **`-a` takes the FULL architecture
string, including `-musl`.** glibc has no suffix (`x86_64`, not `x86_64-glibc`).

| Situation | Flags |
|---|---|
| target **identical** to `HOST_ARCH` (full string) | none (native) |
| same base arch, different libc | `-A <full target>` |
| `i686` on `x86_64` host, same libc | `-A i686` (native 32-bit masterdir) |
| different base arch | `-a <full target>`; plus `-A <hostbase>[-musl]` (target libc) **only when host libc ≠ target libc** |

Verified output from an `x86_64` (glibc) host:

| Target | Flags |
|---|---|
| `x86_64` | *(none)* |
| `x86_64-musl` | `-A x86_64-musl` |
| `i686` | `-A i686` |
| `aarch64` | `-a aarch64` |
| `aarch64-musl` | `-A x86_64-musl -a aarch64-musl` |
| `armv6l` | `-a armv6l` |
| `armv6l-musl` | `-A x86_64-musl -a armv6l-musl` |
| `armv7l` | `-a armv7l` |
| `armv7l-musl` | `-A x86_64-musl -a armv7l-musl` |

From an `x86_64-musl` host (checked by overriding `HOST_ARCH`): `x86_64` →
`-A x86_64`; `x86_64-musl` → no flags; `aarch64` → `-A x86_64 -a aarch64`;
`aarch64-musl` → `-a aarch64-musl` (same libc, **no** `-A`).

Two bugs that were fixed:

1. **`-a` used to strip `-musl`.** Target `armv6l-musl` produced `-a armv6l`, so
   the package actually built was **glibc** despite requesting musl — a silent
   failure, not an error. Now `-a armv6l-musl`.
2. **`-A <hostbase>-glibc` is invalid.** A musl host with a glibc target used to
   produce `-A x86_64-glibc`; that string does not exist in Void. Now `-A x86_64`.

Both are verified **at the flag-generation level**. Not yet tested: that
`xbps-src` accepts `-A x86_64` from a musl host and produces a correct glibc
package (the current dev host is glibc, so that direction has never been run).

Verify without building anything:

```sh
bash -c '. vdev/src/common.sh; . vdev/src/template.sh; . vdev/src/env.sh
         for a in "${ALL[@]}"; do printf "%-14s → %s\n" "$a" "$(flags_for "$a" | xargs)"; done'
```

### Sync

```sh
vdev/tools.sh -sy
```

`git pull --ff-only` on `void-packages`, then copies new/changed templates from
`pkg-template/` into `void-packages/srcpkgs/`. The names copied are recorded in
`void-packages/.git/t4n-staged` (inside `.git`, so `git status` stays clean). A
template later **removed** from `pkg-template/` is cleaned out of `srcpkgs/` on the
next sync; if the name exists upstream in Void, the official recipe is restored via
`git checkout`. Tracking starts from the first sync with this version — older copies
from before that must be cleaned manually (`git -C void-packages status`).

Package names that reach path operations are validated by `pkg_safe` (`name_safe`
plus "must not start with `.` or `-"`); unsafe names are rejected with an error.
`-b` validates every name and template existence **before** cloning/bootstrapping
`void-packages`.

### Upload

```sh
vdev/tools.sh -u tpkg                          # version + arch menus (TTY)
vdev/tools.sh -u tpkg -a x86_64 x86_64-musl    # explicit archs, no menu
vdev/tools.sh -u tpkg -a all                   # every local binary, no arch menu
```

1. `gh auth status`: not logged in → a clear error, and upload/trigger are skipped
   (exit 1). Then checks write access via
   `gh api repos/T4n-Labs/repo-t4nos --jq .permissions.push`; an API failure is
   reported as such, not mistaken for "no permission".
2. **With write:** matches `.xbps` files in `void-packages/hostdir/binpkgs`
   against `pkgname` + subpackages. If multiple versions of the same package exist,
   an interactive **version picker** (grid UI) prompts you to choose exactly which
   version to upload. The **arch menu** (`menu_upload_arch`) then lists only archs
   that actually have a local `.xbps`; `[N] all` (N = number of available archs + 1)
   selects all of them, and empty input defaults to all. `-a`/`--arch` skips the
   menu; `-a all` means "all local binaries" explicitly. It routes the files to tags
   (`noarch` → every supported tag; an architecture outside `archs` → warning and
   skipped), uploads with `--clobber`, then triggers `process.yml` **once** with the
   list of touched tags.
3. **Without write:** upload and trigger are skipped, with a notice that a
   maintainer will build and upload after the PR is merged.
4. Either way, offers `git push`. Before pushing it runs `git pull --rebase
   --autostash`, retries the push up to 3× (2 s apart), and pushes a new branch with
   `-u origin <branch>`. A rebase conflict prints manual resolution steps and does not
   crash or change the exit code. It then offers to open a PR (helper `_git_offer_pr`)
   if `origin` is not `T4n-Labs/repo-t4nos`. The offer is safe without a TTY (EOF =
   "no") and does not change the exit code after a successful upload.

Subpackages are recognised from `subpackages=` **and** from `<name>_package()` functions (e.g. `radare2-devel_package`); both are only read, never executed.

Only files matching the selected version are uploaded; older builds in
`binpkgs` are skipped with a warning. The template is the source of truth, not
"the newest file in the folder". Order matters: **edit template → build → upload**.

Re-uploading a binary **with the same name** (rebuild without bumping `revision`) is
supported: `--clobber` replaces the `.xbps`, and CI detects a `.xbps` newer than its
`.sig2` and re-signs it. Still bump `revision` for changes that must reach users —
clients that already cached a file with that name will not download it again.

Uploaded binaries are **unsigned**. CI signs them. There is a short window where
an asset exists without its `.sig2` — do not announce a release before the
workflow is green. Local `.sig2` files (from your own key) are deliberately not
uploaded: a signature made with a different key fails client verification. CI is
the single signer.

## 7. CI/CD Pipeline

### Triggers

- `push` to `main` (any path) — reconciles `json/<tag>/packages.json` with
  `pkg-template/**`; `commit` only commits when the result differs. The `process`
  job (signing) is skipped on `push`, so only `prepare`, `json` and `commit` run.
  The commit made by `commit` only touches `json/**` and carries `[skip ci]`, so it
  cannot loop.
- `workflow_dispatch` with inputs `tags` (default `all`) and `yank` (default `""`) — called by
  `vdev/tools.sh -u` (tags) or `vdev/tools.sh -r` / `--yank` (tags + yank).
- `schedule` (`23 */6 * * *`) as a safety net; a no-op when nothing needs processing.

`process.yml` deliberately has no `pull_request` trigger and no unfiltered `push`:
uploading a release asset fires no event, and events created by `GITHUB_TOKEN` do not
trigger other workflows. `concurrency: { group: repo-process, cancel-in-progress: false }`
queues runs.

`test.yml` is the other workflow allowed to use `push`/`pull_request` (explicit approval;
isolated from `process.yml`, `contents: read`, no secrets; see §15).

### Jobs

| # | Job | Secret | Reads templates | Task |
|---|---|---|---|---|
| 1 | `prepare` | no | no | resolve tags, create missing ones (idempotent) |
| 2 | `process` ×9 | **yes** | **no** | index, sign, prune per tag |
| 3 | `json` ×9 | no | yes | repodata + template → `packages.json` |
| 4 | `commit` | no | no | commit `json/**` once, only if changed |

⚠️ **Container shell trap (§14):** the Void container runs `run` blocks under `sh`,
which does not support `pipefail`. The `json` job step that starts with
`set -euo pipefail` therefore uses `shell: bash` (already applied in `process.yml`;
keep it). The `process` job is unaffected because its `pipefail` lives inside
`process-tag.sh`, invoked with `bash`.

### Permissions and pinning in `process.yml`

- Default `permissions` is `contents: read`; `prepare`, `process` and `commit` raise
  it to `contents: write` themselves (create releases / upload-delete assets / push
  `json/`), while `json` stays `contents: read`.
- Actions are pinned to commit SHAs (`checkout` v4.3.1, `upload-artifact` v4.6.2,
  `download-artifact` v4.3.0); update them deliberately, never back to floating tags.
- `persist-credentials: false` on the checkout of `process` (secret holder) and `json`.
- Container image: `ghcr.io/void-linux/void-glibc-full:${{ vars.VOID_IMAGE_TAG || 'latest' }}`.
  To pin, set the repo variable `VOID_IMAGE_TAG` to a dated tag. Until it is set the
  image falls back to `latest` (**not pinned**; see §12).

### Inside `process` (per tag)

```
inventory   list assets (name + updated_at) via the paginated API
plan        per package name, walk candidates from highest to lowest version
            (xbps-uhelper getpkgname / cmpver — never regex)
            is_yanked = true → skip immediately (add to prune list)
            trusted = .sig2 exists AND is not older than the .xbps → picked, no download
            otherwise (no .sig2, or .xbps newer than .sig2) → download + verify
verify      read props.plist inside the .xbps; the asset name must equal
            <pkgver>.<architecture>.xbps exactly; failure → REJECTED (left in place,
            NOT deleted), the walk continues to the next lower version
prune       yanked files + candidates BELOW the picked, verified version
unsigned    = picked files without a fresh .sig2
skip        unsigned and prune empty, repodata exists and is not older than the .xbps
            → only delete orphan .sig2, done
[1/3] index xbps-rindex -a *.xbps            → <tag>-repodata
[2/3] sign  xbps-rindex --sign               → public key embedded in repodata
[3/3] sign  xbps-rindex --sign-pkg           → .sig2 for unsigned packages only
upload      new repodata + new .sig2 FIRST
prune       delete old .xbps + .sig2 LAST, then orphan .sig2
```

Details worth knowing:

- **Download retry.** Every asset download is attempted up to 3× (2 s apart). If all
  attempts fail, the asset is recorded as `rejected` and the walk continues to the next
  candidate; the job only exits 1 when an already-**chosen** asset cannot be downloaded.
- **`cmpver` calibration.** Rather than assuming whether `xbps-uhelper cmpver`
  reports via stdout or exit code, the script runs two probes with known answers
  and matches the signature. If both probes look identical, pruning is aborted
  rather than risking deletion of the wrong version.
- **A failed verification deletes nothing.** A rejected newest version is left on the
  release, the valid older version keeps being served and is not pruned. If one
  package name has no verified version at all, only a warning is printed and all its
  files are left alone; if **no** package passes in the tag, the job fails (`exit 1`).
  A rejected asset does not cause repodata to be re-uploaded on every run; fix it by
  re-uploading under the correct name and deleting the bad one manually.
- **Same-name re-upload.** A `.xbps` whose `updated_at` is newer than its `.sig2`'s is
  considered stale: it is re-verified, re-indexed, and its `.sig2` is regenerated.
- **Orphan `.sig2`** (its `.xbps` no longer exists) is deleted at the very end, after upload.
- **A trusted file that fails re-verification** (an anomaly) stops the job without
  changing anything.
- **Empty tag.** If there is no `.xbps` at all, orphan `.sig2` files and the stale
  repodata are removed so clients do not read an index pointing at deleted files.
- **Yank.** If `yank` parameter is set (e.g. `tpkg:1.1.0_2`), that specific version is skipped and added to the prune list, effectively removing it from the index and release after the new index is signed.

### `packages.json` schema

`json/<tag>/packages.json` is a JSON array. Metadata comes from `index.plist`
inside the repodata; fields absent there are taken from the template.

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

| Field | Source |
|---|---|
| `name` | `pkgname` |
| `version` | from repodata `pkgver` (`<name>-<version>_<revision>` → version without revision); `template` category: the template's `version` |
| `revision` | from repodata `pkgver` (`<name>-<version>_<revision>` → revision); `template` category: the template's `revision` |
| `arch` | the tag |
| `archs` | template `archs`, expanded (contract in §4); subpackages without a template fall back to `[tag]` |
| `size` | `.xbps` asset size (bytes); fallback repodata `filename-size`; `null` for `template` |
| `category` | `xbps` (binary exists in this tag) or `template` (template only, binary not built yet) |
| `desc` | `short_desc` (repodata, fallback template) |
| `homepage`, `maintainer`, `license` | repodata, fallback template |
| `distributor` | template only |
| `depends`, `makedepends`, `hostmakedepends` | template only; whitespace-separated tokens as a string array; `[]` when absent |

The JSON does **not** contain `filename`, `url` or `status`; clients build the download
URL from `<BASE>/<tag>/<pkgver>.<arch>.xbps`.

Subpackages (`-dbg`, `-doc`, `-devel`) have no template of their own, so their
`archs` falls back to `[tag]`.

## 8. Keys

```sh
ssh-keygen -t rsa -b 4096 -m PEM -f key.pem -N ""
cp key.pem.pub keys/key.pem.pub
gh secret set SIGN_KEY --env signing -R T4n-Labs/repo-t4nos < key.pem
```

- Back up `key.pem` offline. It is gitignored. **Never commit it.**
- Environment `signing` is intended to be restricted to branch `main`. As of
  24 Nov 2026 the branch restriction is **not configured** (§12); the secret
  exists and signing works, but the "main only" guarantee is not yet enforced.
- Only `keys/key.pem.pub` is public. `ssh-keygen` writes it in OpenSSH format
  (`ssh-rsa AAAA…`). The fingerprint you announce is the **XBPS** fingerprint:
  take it from the first key-import prompt (§12), not from `ssh-keygen -l`.
- Publish the fingerprint (README + website) so users can verify the first import.

**Rotation:** generate a new key → update the secret → dispatch `process.yml`
with `tags=all` (everything re-signed) → announce the new fingerprint → users
delete the old `.plist` and re-sync.

## 9. Filename Characters — Verified

Tested against a throwaway release:

| Uploaded | Stored | Download URL |
|---|---|---|
| `libfake++-1.0_1.x86_64.xbps` | unchanged | raw `+` **200**, `%2B` **200** |
| `libsigc++-2.0_1.x86_64.xbps` | unchanged | — |
| `gtk+3-3.24_1.x86_64.xbps` | unchanged | — |
| `foo~bar-1.0_1.x86_64.xbps` | `foo.bar-1.0_1.x86_64.xbps` | broken name |

`+` is safe; packages such as `libstdc++`, `gtk+3`, `libsigc++` may be packaged
here. `~` is renamed to `.`.

The dangerous part: the renamed result `foo.bar-...` **passes** a character
allowlist, because `.` is legal — while `props.plist` inside the package still
says `foo~bar-1.0_1`. The repodata then points at a file that does not exist and
the client gets 404.

That is why the real guard is **name verification**, not a character blocklist:
after download, read `props.plist` and require the asset name to equal
`<pkgver>.<architecture>.xbps` exactly. Parsing a plist is data parsing, not code
execution, so it stays safe inside the secret-holding job.

Characters outside `[A-Za-z0-9._+-]` are rejected up front. `:`, spaces and
parentheses have not been tested — do not assume they are safe. The Worker uses
the same allowlist: anything else gets 404 even if the file exists on the release.

## 10. Release Checklist

- [ ] Template correct: `archs`, `checksum`, `version` / `revision` convention
- [ ] If you touched the parser: run `expand_archs` on the §4 examples, results match
- [ ] If you touched `flags_for`: run the §6 verification, output matches the table
- [ ] `bash tests/run.sh` is green locally, and the `test` job is green on the PR (§15)
- [ ] Local build on the host plus at least one cross target
- [ ] `vdev/tools.sh -u <pkg>` → workflow triggered
- [ ] All CI jobs green (`gh run watch -R T4n-Labs/repo-t4nos`)
- [ ] `json/<tag>/packages.json` lists the package with `category: xbps` for the expected architectures (and it appears on the website)
- [ ] `xbps-install -S && xbps-install <pkg>` succeeds on a clean test system
- [ ] Old version gone from the release tag (`gh release view <tag>`)

## 11. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `json` job: `set: Illegal option -o pipefail` | container runs `sh`; keep `shell: bash` on that step (§14) |
| `::error::… REJECTED` in the `process` job | asset name ≠ package contents; the asset is left in place and the valid older version keeps being served. Re-upload under the right name, delete the bad one manually |
| Client: signature failure after a same-name re-upload | `.xbps` is newer than `.sig2`; CI re-signs on the next run — speed it up with `gh workflow run process.yml -R T4n-Labs/repo-t4nos -f tags=<tag>` |
| `bash tests/run.sh` fails locally but is green in CI (or vice versa) | check the `bash` (≥ 4.4), `python3` (≥ 3.8) and `awk` flavour (mawk vs gawk); run one suite (`bash tests/run.sh -v vdev`) or one test (`python3 tests/test_process_tag.py ProcessTag.<test_name> -v`) — §15 |
| `test` job red on a PR | open the `test` job log; every failure names a file and a test. If `test_invariants` fails, the change violates `CLAUDE.md` §2 — fix the change, do not weaken the test. A red `docs` suite saying `tests/` is missing → the repo's `CLAUDE.md` is an old version |
| `FIX: <pkg>/FIX.sh not trusted` | normal for a new/changed FIX.sh: review `pkg-template/<pkg>/FIX.sh`, answer `y` (stored per hash). Without a terminal use `T4N_TRUST_FIX=1` — only after reviewing |
| `tools -s` finishes with exit 1 | some architecture failed to bootstrap, or ARM targets were skipped because qemu is unavailable; fix the cause (install qemu for ARM targets) and rerun `tools -s` (existing ones are skipped) |
| musl job fails | package not musl-ready → list archs explicitly, or fix the build |
| ARM build skipped | `nocross=` in the template — expected, or adapt for cross |
| Cross build takes hours | toolchain built from source; check `xbps-query -Rs cross-…` first (§14) |
| `props.plist` unreadable | asset is not a valid xbps package (e.g. a test dummy) |
| Asset name ≠ package contents | GitHub renamed a character; rename the package |
| Empty tag / sync 404 | no package landed in that tag yet; build the `noarch` tools first |
| 404 via `repo.t4nlabs.web.id` but release URL works | domain/Worker not active or DNS wrong → use the release URL, contact Founder |
| Install fails right after `-u` | binaries not signed yet; wait for the workflow |
| `commit json` warns 3× | branch protection blocks the bot's push; allow Founder + `github-actions` bypass, or drop the PR requirement |
| Website stale | index not regenerated; check the `json` and `commit` jobs |
| Domain looks broken | run `bash vdev/DNS-check.sh` and compare with §13 |

## 12. Implementation Status

Updated 6 December 2026. Every "verified" row has command output, sandbox test or
CI log evidence; everything else is marked explicitly.

### Verified

| Item | Evidence |
|---|---|
| `flags_for` correct for the 9 targets from an `x86_64` host; `x86_64-musl`, `i686`, `aarch64` hosts checked by overriding `HOST_ARCH` | test output (25 Nov), matches the §6 table |
| **Signing works** — tags hold `.xbps` + `.sig2` + `<tag>-repodata` | Releases screenshot (`tpkg-1.1.0_1`, then `_2`) (24 Nov) |
| `FINGERPRINT` in `setup.sh` = MD5 of the `keys/key.pem.pub` blob | recomputed (25 Nov) |
| `json/<tag>/packages.json` ×9 already committed by CI | `ls json/*` |
| `.github/workflows/` = 4 files (`process.yml`, `process-tag.sh`, `gen-json.py`, `test.yml`); `vdev/src/` = 9 modules (added list.sh); `tests/` = 12 files | `ls`, `test_invariants` |
| `process.yml` = 4 jobs; `json` step uses `shell: bash`; per-job `permissions`; actions pinned to SHAs | `grep` + `yaml.safe_load` |
| **`bash tests/run.sh`: 9 suites, 465 checks, all passing** (syntax 45, runner 8, invariants 26, workflows 15, docs 14 [1 skipped when `CLAUDE.md` is not in the repo], parser parity 11, gen-json 15, process-tag 29, vdev 302) | local output 6 Dec 2026 (bash 5.2, python 3.12) |
| Bash/awk ≡ Python parser: edge cases for `#`/quotes/escapes/trimming, `archs` (`""`, `noarch`, `all`, `*`, `~`, `~~`, comma/space), anti-glob against cwd, "poisoned" recipes never executed | `tests/test_parser_parity.py` |
| `process-tag.sh` (stubs): same-name re-upload → re-sign, a newer version failing verification does not delete the older one, no churn on the next run, orphan `.sig2`, empty tag, corrupt trusted file, upload before delete (Invariant 4), `SIGN_KEY` never leaks and the key file is removed, `yank` parameter correctly skips and prunes. | `tests/test_process_tag.py` |
| `vdev/` + `setup.sh` (sandboxed): name guards, menu `08`/`09`, validation before setup, `cmd_setup` (9 masterdirs, restricted, exit codes), `ensure_env`, `-U`/`-c`/`-z`/`-f`, FIX.sh (trust, clean env, failures), `cmd_sync` (upstream restore + backup), `cmd_upload` routing incl. `*_package()` and version picker, `cmd_rollback` and `cmd_yank`, `git_offer`, `setup.sh` | `tests/test_vdev.sh` |
| `run.sh` cleans `/tmp` (also after SIGTERM), writes nothing into the repo, strips tokens from the environment | `tests/test_runner.py` |
| Test effectiveness: 38 mutations (previously found bugs and invariant violations) injected into a copy of the repo (mutation check) — every one made the suite fail | one-off script outside the repo, 27–28 Nov |
| `test.yml` is valid (`yaml.safe_load`), separate from `process.yml`, `contents: read`, no secrets, actions pinned to SHAs | `test_workflows`, `test_invariants` |
| `bash -n`, `sh -n`, `ast.parse`, `yaml.safe_load`, JSON valid | command output |

### Outstanding / not applied

| Item | State |
|---|---|
| End-to-end `xbps-install -S` through the domain | not done |
| Real behaviour of `gh release upload --clobber` (does the `.xbps` `updated_at` advance?) and `xbps-uhelper cmpver` with a full `pkgver` | tested with stubs only; verify in real CI |
| Void container image not pinned | repo variable `VOID_IMAGE_TAG` not set → `latest` |
| Worker + domain live | `DNS-check.sh` 14/14 (22 Nov), not re-verified |
| Branch protection, ruleset | **absent** (24 Nov, not re-verified) — deferred until public usability is proven |
| Environment `signing` restricted to `main` | `deployment-branch-policies` 404 (24 Nov) → not restricted |
| `CONTRIBUTING*`, LICENSE | absent / undecided |
| Tags `armv6l-musl`, `armv7l-musl` | no binary package yet → `xbps-install -S` 404 for those architectures |
| `./tools` and `./vdev/tools` (no `.sh`) | `tools.sh` can resolve symlinks, but no such symlinks exist in the repo |
| Mandatory `archs=noarch` rule | **not applied** — the current `tpkg` template does not set `archs`; add `archs=noarch` for pure script packages |
| PyYAML on the dev machine | not installed → use the structural probes in §14 (the suite uses PyYAML only when present) |
| `test.yml` on real GitHub Actions | **not re-verified**; only the local suite is verified green (9/9, 465 checks) |
| `shellcheck` | optional (`T4N_SHELLCHECK=1 bash tests/run.sh syntax`), not run (not installed in the sandbox) |
| Outside the suite's scope | `DNS-check.sh` (needs network), `vdev/worker/index.js` (only the allowlist and tag list, statically), real `xbps-src` / `gh` / `xbps-rindex` behaviour |
| Suite platform | Linux only (GNU `stat -c`, `find -printf`); macOS/BSD not supported |
| `-s` (9 masterdirs), `-U`, `-z`, and `radare2/FIX.sh` against a real `xbps-src` | claimed 24 Nov; not rerun in this audit |
| Scope of `zap` / host masterdir naming | `zap` deletes the default masterdir and then every existing `masterdir-*`; the host masterdir naming in a real `xbps-src` is not verified |
| `flags_for` from an `i686` host for musl targets yields `-A i686-musl` (an architecture Void does not provide) | not tested and not changed; an i686 host is unusual |

Remaining order: set `VOID_IMAGE_TAG` → verify `--clobber`/`updated_at` in real CI →
`xbps-install -S` on a clean system with a **manual conf pointing at the domain** →
hardening (branch protection, Environment restriction).

**Important:** `setup.sh` points at the domain (Worker) by default, so running it
does exercise the Worker. If `T4N_BASE` is overridden to the release URL, the Worker
is not tested. An end-to-end test can write the conf manually:

```sh
echo 'repository=https://repo.t4nlabs.web.id/x86_64' | sudo tee /etc/xbps.d/10-t4nos.conf
sudo xbps-install -S
```

## 13. Verifying the `repo.t4nlabs.web.id` Domain

`vdev/DNS-check.sh` tests the domain without any XBPS binary. It is read-only, so
anyone with `curl` (and `dig` for the DNS part) can run it.

```sh
bash vdev/DNS-check.sh                  # DNS, TLS, Worker behaviour
PROBE=ping.txt bash vdev/DNS-check.sh   # + proxy 200 / Range / identical content
```

Optional variables: `BASE`, `WEB`, `GH`, `TAG` (default `x86_64-musl`), `PROBE`.
The script exits 0 only if every check passes.

| Group | What is checked |
|---|---|
| DNS | `t4nlabs.web.id` NS on Cloudflare; `repo` does not point at GitHub Pages |
| Worker | `/` → 302 to website; `/<tag>` and `/<tag>/` → 302 to release page; unknown tag → 404; invalid file name → 404; POST → 405 |
| Proxy | HEAD/GET → 200, Range → 206, content via domain equals content from GitHub (only with `PROBE`) |

Proxy test with a real file (needs write access, so the Founder runs it):

```sh
echo ping-ok > ping.txt
gh release upload x86_64-musl ping.txt -R T4n-Labs/repo-t4nos
PROBE=ping.txt bash vdev/DNS-check.sh
gh release delete-asset x86_64-musl ping.txt -R T4n-Labs/repo-t4nos -y
```

CI ignores assets other than `.xbps`, so `ping.txt` does no harm, but delete it
afterwards. `<tag>-repodata` returns 404 until a package has been processed; that
is expected, not a domain failure.

Reference result (22 November 2026): 14 passed, 0 failed.

## 14. Build & CI Traps — Verified

### `sh`, not `bash`, inside the Void container

CI log for the `json` job (23 Nov 2026):

```
shell: sh -e {0}
1: set: Illegal option -o pipefail
Error: Process completed with exit code 2.
```

The runner does not recognise the Void container as a bash-default distro, so the
`run` block executes under `sh`. `set -o pipefail` is unknown there → the step
dies on line 1, before any command runs. At the time **all 9 `json` jobs failed**; this is now fixed.

Fix (applied): `shell: bash` on the step whose `run` block starts with `set -euo pipefail`.
`bash` is already installed by the green **Install tools** step, so later steps
may use it. Do not set `defaults.run.shell: bash` at job level — that would force
Install tools to use bash before bash exists.

### `CTRL+C` on Interactive Menus

Pressing `CTRL+C` while a menu prompt was waiting for input used to cause a `read: Input/output error`. This is now fixed by adding a `trap '...' INT` at the top of `tools.sh` and using a safe `_read_prompt` helper that suppresses bash's I/O error when a signal is caught.

### Cross toolchains may be built from source

```
ERROR: Could not find package 'cross-aarch64-linux-gnu'
=> xbps-src: installing cross compiler: cross-aarch64-linux-gnu ...
```

When the cross toolchain is unavailable as a binary package, `xbps-src` builds it
from source: binutils, two-stage GCC, libc headers. That is **1–3 hours** per
target on a laptop, not minutes. Check before attempting cross:

```sh
xbps-query -Rs cross-aarch64-linux-gnu
xbps-query -Rs cross-armv7l-linux-gnueabihf
```

For pure shell/script packages this work is entirely wasted — see the next item.

### Script packages without `archs=noarch` trigger pointless cross builds

`tpkg` contains shell plus `.sh` modules with an unversioned `depends="xbps"`.
The current template (`revision=1`) does **not** declare `archs`, so `-b` treats it
as supporting all 9 tags and builds 9 times including 5 cross targets — triggering
the GCC build above just to copy six `.sh` files. Add `archs=noarch` to pure script
templates so they build once and fan out.

One `noarch` build produces a single `.noarch.xbps` that `cmd_upload` fans out to
every supported tag. **It saves build time, not storage**: the same file is stored
once per tag (9×).

⚠️ **Do not apply this blanket rule.** A Python package with
`build_style=python3-pep517` (example: `letx`, still in `pkg-template/`) can carry in its `index.plist` `run_depends: python3>=3.14.0_1<3.15.0_1`
— a bound generated automatically from the python3 present in the masterdir at build
time. Making it `noarch` means one file carries one host-derived bound, which may be
unsatisfiable on architectures whose python3 revision differs. Check first (replace
`<pkg>-<version>_<revision>`):

```sh
cd void-packages/hostdir/binpkgs
for f in <pkg>-<version>_<revision>.*.xbps; do
  printf '%s: ' "$f"
  bsdtar -xOf "$f" props.plist | grep -A2 run_depends | tr -d '\n\t '
  echo
done
```

Safe `noarch` criteria: no compiled ELF **and** no dependency with an
auto-generated version bound.

### `-A` triggers auto-bootstrap, and its message says ERROR

```
=> ERROR: tpkg is not a bootstrap package and cannot be built without bootstrapping first.
=> binary bootstrapping for x86_64-musl in .../masterdir-x86_64-musl...
=> xbps-src: installing base-chroot...
```

This is **not a failure**. `ensure_env` only guarantees the clone, the host
masterdir, and the restricted flag; other architecture masterdirs may still be
missing (for example, `-s` skipped ARM targets because qemu was unavailable, or a
full setup was not run). Once `-A` points at a masterdir that does not exist,
`xbps-src` creates it mid-build. The proof is the following lines continuing.

The cost is bounded: from an `x86_64` glibc host, 9 targets need only
**3 masterdirs** — `masterdir-x86_64` (native), `masterdir-x86_64-musl` (shared by
`x86_64-musl`, `aarch64-musl`, `armv6l-musl`, `armv7l-musl`), and `masterdir-i686`.

### Pruning only runs on processed tags

`-u` triggers `process.yml` with the list of touched tags, not all 9. Old versions
in other tags persist until those tags are processed. For a full sweep:

```sh
gh workflow run process.yml -R T4n-Labs/repo-t4nos -f tags=all
```

Unchanged tags skip quickly (`tidak ada yang perlu diproses`).

### Checks that cannot be run

`python3 -c "import yaml; yaml.safe_load(...)"` fails with
`ModuleNotFoundError: No module named 'yaml'` on the dev machine. **Do not count
it as passed.** Find the package name first (`xbps-query -Rs pyyaml`), install it,
then run. Dependency-free alternative — a structural probe, not a full parse:

```sh
grep -nE '^  [a-z][a-z-]*:$' .github/workflows/process.yml   # job keys
grep -n $'\t' .github/workflows/process.yml                  # tabs, must be 0
gh api repos/T4n-Labs/repo-t4nos/actions/workflows --jq '.workflows[]|{name,path,state}'
```

The last line validates on GitHub's side: if `process.yml` appears with
`state: active`, GitHub parsed it successfully.

## 15. Testing (local and CI)

The official suite lives in `tests/` and runs with one command that is identical on a
laptop and in GitHub Actions:

```sh
bash tests/run.sh                  # every suite (~ 20 seconds)
bash tests/run.sh -v               # show every passing test
bash tests/run.sh vdev process_tag # only selected suites
bash tests/run.sh -l               # list suites
python3 tests/test_process_tag.py ProcessTag.test_prune_happens_after_all_uploads_invariant_4 -v   # one test
```

Requirements: `bash` ≥ 4.4, `python3` ≥ 3.8 (stdlib only), `git`, `tar`, `awk` (mawk and
gawk are both supported; the Ubuntu CI runner uses mawk). No `pip`, no network, no root,
no secrets. Linux only.

| Suite | File | What it tests |
|---|---|---|
| `syntax` | `test_syntax.sh` | `bash -n`, `sh -n`, `ast.parse`, `setup.sh` free of bashisms, tabs in YAML |
| `runner` | `test_runner.py` | `run.sh`: `/tmp` cleanup (also after SIGTERM), exit codes, tokens removed from the environment |
| `invariants` | `test_invariants.py` | `CLAUDE.md` §2 invariants statically, fingerprint = public key, the 9-tag list |
| `workflows` | `test_workflows.py` | SHA pins, `permissions`, triggers, `persist-credentials`, `test.yml` isolation |
| `docs` | `test_docs.py` | relative links, ID↔EN parity, `-b` examples use existing templates, JSON schema |
| `parser_parity` | `test_parser_parity.py` | Bash/awk ≡ Python, literal expected values, anti-glob, recipes never executed |
| `gen_json` | `test_gen_json.py` | `version` from `pkgver`, asset sizes, `xbps` vs `template`, output schema |
| `process_tag` | `test_process_tag.py` | `process-tag.sh` with stub `gh` / `xbps-*` |
| `vdev` | `test_vdev.sh` | `vdev/` integrated with stubs, and a sandboxed `setup.sh` |

Principles:

- **Stubs, not the real system.** `gh`, `xbps-uhelper`, `xbps-rindex`, `bsdtar`, `id`,
  `xbps-install` and `xbps-src` are faked through `PATH` in a temporary directory.
  `setup.sh` only ever runs with a temporary `CONF_FILE`; nothing touches `/etc`.
- **Always clean.** All temporary files live in one directory removed by a `trap`
  (EXIT/INT/TERM/HUP). The runner strips `GH_TOKEN`, `GITHUB_TOKEN` and `SIGN_KEY` from the
  environment and isolates git configuration. Nothing is written into the repo
  (`PYTHONDONTWRITEBYTECODE=1`).
- **No binaries in Git (Invariant 1).** `.xbps` fixtures are generated while the tests run
  (a tar holding `props.plist`) and are never committed.
- **Recipes are only parsed (Invariant 3).** The tests use "poisoned" recipes (`$(touch …)`,
  backticks, `; touch …`) to prove nothing gets executed.
- **FIX.sh is not executed by the tests.** The trust/env/failure mechanics are tested with synthetic
  FIX.sh files in a temporary directory; the repo's own FIX.sh only gets syntax and static checks.
- **Every fixed bug has a regression test**, and the tests' effectiveness is validated by
  re-injecting those bugs (§12).

### CI: `.github/workflows/test.yml`

- **Separate** from `process.yml` (which holds `SIGN_KEY`). Triggers: `pull_request`, `push`
  to `main` (`paths` filter: `vdev/**`, `.github/workflows/**`, `setup.sh`,
  `pkg-template/**`, `tests/**`, `keys/**`, `vdocs/**`, `README*.md`, `.gitignore`), and
  `workflow_dispatch`. Pushes to other branches are covered through PRs.
- `permissions: contents: read` only; no `secrets`, no `environment`. Actions are pinned to
  the same SHAs as `process.yml`; `persist-credentials: false`; `timeout-minutes: 10`;
  `concurrency` cancels older runs on the same ref. The only command is
  `bash tests/run.sh -v`.
- `pull_request` from forks is safe: a read-only token and no secrets. **Do not** switch to
  `pull_request_target` or `workflow_run`; `test_invariants` will fail.
- **Invariant 9 exception:** `test.yml` may use `push`/`pull_request`; `process.yml` may
  use `push` to `main` (reconcile json; `process` job skipped on push), plus
  `workflow_dispatch` and `schedule`. A new file in `.github/workflows/` makes
  `test_inv9_only_known_workflow_files` fail until the list is updated deliberately.

### Adding or changing tests

- Changing a parser (`template.sh` or `gen-json.py`) → change both and add cases to
  `test_parser_parity.py`.
- Changing the JSON schema → `test_gen_json.py` and the §7 table (guarded by `test_docs.py`).
- Changing the `process-tag.sh` flow → scenarios in `test_process_tag.py`.
- Changing a workflow → `test_workflows.py` / `test_invariants.py`.
- Never weaken an invariant test to make a change pass: fix the change, or get explicit
  approval and amend `CLAUDE.md` first.
- `shellcheck` is optional: `T4N_SHELLCHECK=1 bash tests/run.sh syntax`.

### Scope limits

Not tested automatically: `DNS-check.sh` (needs network), the contents of
`vdev/worker/index.js` other than the allowlist and tag list, and real `xbps-src`, `gh` and
`xbps-rindex` behaviour — the latter is only proven with stubs until there is a real CI run
(§12).

---

**T4n Labs ◉ Gh0sT4n** — *Empowering the T4n Labs ecosystem.*
