"""Pustaka kecil untuk tests/*.py — stdlib saja. Tidak pernah menulis ke repo.

Semua direktori sementara dibuat lewat mkdtemp() dan dihapus saat proses keluar
(atexit), termasuk setelah SIGINT/SIGTERM/SIGHUP.
"""
import atexit
import json
import re
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.environ.get("T4N_REPO") or os.path.join(HERE, ".."))
VERBOSITY = 2 if os.environ.get("T4N_VERBOSE") == "1" else 1
ALL_TAGS = ["x86_64", "x86_64-musl", "aarch64", "aarch64-musl",
            "armv6l", "armv6l-musl", "armv7l", "armv7l-musl", "i686"]
GEN_JSON = os.path.join(REPO, ".github", "workflows", "gen-json.py")
# `void-packages/` adalah clone besar milik developer (di-.gitignore) dan bukan
# bagian dari repo ini: semua pemeriksaan statis WAJIB melewatinya.
REPO_SKIP_DIRS = {".git", "void-packages"}

_dirs = []
_STUB_DIR = None


def stub_bin_dir():
    """Direktori stub global: `xbps-uhelper arch` dkk. TIDAK pernah memakai biner asli."""
    global _STUB_DIR
    if _STUB_DIR is not None:
        return _STUB_DIR
    d = tempfile.mkdtemp(prefix="t4n-stubs.", dir=os.environ.get("T4N_TMP") or None)
    _dirs.append(d)
    helper = os.path.join(d, "xbps-uhelper")
    with open(helper, "w", encoding="utf-8") as f:
        f.write("""#!/usr/bin/env python3
import re, sys
cmd = sys.argv[1]
if cmd == "arch":
    print("x86_64")
elif cmd == "getpkgname":
    print(re.sub(r"-[^-]*$", "", sys.argv[2]))
elif cmd == "cmpver":
    def key(v):
        rev, base = 1, v
        m = re.match(r"^(.*)_(\\d+)$", v)
        if m:
            base, rev = m.group(1), int(m.group(2))
        parts = []
        for p in re.split(r"[.]", base):
            parts.append((0, int(p)) if p.isdigit() else (1, p))
        return (parts, rev)
    a, b = key(sys.argv[2]), key(sys.argv[3])
    sys.exit(1 if a > b else (255 if a < b else 0))
""")
    os.chmod(helper, 0o755)
    for name in ("xbps-query", "bsdtar", "xbps-rindex"):
        p = os.path.join(d, name)
        with open(p, "w", encoding="utf-8") as f:
            f.write("#!/usr/bin/env bash\nexit 0\n")
        os.chmod(p, 0o755)
    _STUB_DIR = d
    return d


def _cleanup():
    for d in _dirs:
        shutil.rmtree(d, ignore_errors=True)


def _on_signal(signum, _frame):
    sys.exit(128 + signum)


atexit.register(_cleanup)
for _s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
    signal.signal(_s, _on_signal)


def mkdtemp(prefix="t4n-py."):
    d = tempfile.mkdtemp(prefix=prefix, dir=os.environ.get("T4N_TMP") or None)
    _dirs.append(d)
    return d


def write(path, text, mode=None, newline=None):
    """Tulis berkas; buat direktori induk bila perlu (juga untuk path relatif)."""
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline=newline) as f:
        f.write(text)
    if mode is not None:
        os.chmod(path, mode)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def read_if_file(path):
    """Baca hanya berkas reguler (mengabaikan symlink rusak/direktori)."""
    try:
        if not os.path.isfile(path):
            return ""
        return read(path)
    except OSError:
        return ""


def repo_files(skip=None):
    """Path relatif seluruh berkas repo, melewati .git dan void-packages/."""
    skipped = set(REPO_SKIP_DIRS if skip is None else skip)
    for d, dirs, files in os.walk(REPO):
        dirs[:] = sorted(x for x in dirs if x not in skipped)
        for f in sorted(files):
            yield os.path.relpath(os.path.join(d, f), REPO)


def clean_env(**extra):
    env = {k: v for k, v in os.environ.items()
           if k not in ("GH_TOKEN", "GITHUB_TOKEN", "SIGN_KEY", "SIGNEDBY", "TAG", "GH_REPO")}
    # Jangan pernah menulis __pycache__ ke dalam repo selama suite berjalan.
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env.setdefault("LC_ALL", "C")
    stub = stub_bin_dir()
    if "PATH" in extra:
        # PATH eksplisit milik test (mis. process-tag) tetap menang; stub hanya cadangan.
        p = extra["PATH"]
        extra["PATH"] = p if stub in p.split(os.pathsep) else p + os.pathsep + stub
    else:
        env["PATH"] = stub + os.pathsep + env.get("PATH", "")
    env.update(extra)
    return env


def bash(script, cwd=None, env=None, input=None, args=()):
    """Jalankan `bash -c script` dan kembalikan CompletedProcess (text)."""
    return subprocess.run(["bash", "-c", script, "bash", *args], cwd=cwd,
                          env=env or clean_env(), input=input,
                          capture_output=True, text=True)


def vdev_src(*mods):
    mods = mods or ("common", "template")
    return "; ".join('. "%s/vdev/src/%s.sh"' % (REPO, m) for m in mods) + "; "


def run_gen_json(cwd, tag):
    """Jalankan gen-json.py (black-box) di cwd; kembalikan (proc, daftar entri JSON)."""
    p = subprocess.run([sys.executable, GEN_JSON], cwd=cwd,
                       env=clean_env(TAG=tag), capture_output=True, text=True)
    out = os.path.join(cwd, "json", tag, "packages.json")
    data = json.loads(read(out)) if os.path.isfile(out) else None
    return p, data


def _trunc(x, n=300):
    x = x if isinstance(x, str) else repr(x)
    return x if len(x) <= n else x[:n] + "…(+%d)" % (len(x) - n)


class TestCase(unittest.TestCase):
    """unittest.TestCase dengan pesan gagal yang dipotong (tanpa membuang seluruh dokumen)."""

    def assertIn(self, member, container, msg=None):
        if member not in container:
            self.fail("%s%r tidak ada di %s" % ((msg + ": ") if msg else "", member, _trunc(container)))

    def assertNotIn(self, member, container, msg=None):
        if member in container:
            self.fail("%s%r tidak boleh ada di %s" % ((msg + ": ") if msg else "", member, _trunc(container)))

    def assertRegex(self, text, regex, msg=None):
        if not re.search(regex, text):
            self.fail("%spola %r tidak cocok di %s" % ((msg + ": ") if msg else "", regex, _trunc(text)))

    def assertNotRegex(self, text, regex, msg=None):
        m = re.search(regex, text)
        if m:
            self.fail("%spola %r cocok: %r" % ((msg + ": ") if msg else "", regex, _trunc(m.group(0))))


def no_comments(text):
    """Buang baris komentar penuh (# ...) — untuk pemeriksaan kata terlarang."""
    return "\n".join(l for l in text.splitlines() if not l.lstrip().startswith("#"))


def signal_name(signum):
    try:
        return signal.Signals(signum).name
    except ValueError:
        return "SIG%d" % signum


def main():
    unittest.main(verbosity=VERBOSITY)


# ── pembantu parsing workflow YAML tanpa PyYAML (regex sederhana, cukup untuk berkas kita) ──


def job_blocks(text):
    """{nama_job: teks_blok} dari bagian `jobs:` (job berindentasi 2 spasi)."""
    m = re.search(r"^jobs:\s*$", text, re.M)
    if not m:
        return {}
    parts = re.split(r"^  ([A-Za-z0-9_-]+):\s*$", text[m.end():], flags=re.M)
    return dict(zip(parts[1::2], parts[2::2]))


def on_block(text):
    m = re.search(r"^on:\s*\n((?:[ ]+.*\n|\n)+)", text, re.M)
    return m.group(1) if m else ""


def on_events(text):
    return set(re.findall(r"^  ([a-z_]+):", on_block(text), re.M))


def event_paths(text, event):
    m = re.search(r"^  %s:\s*\n((?:    .*\n)+)" % re.escape(event), on_block(text), re.M)
    if not m:
        return []
    pm = re.search(r"^    paths:\s*\n((?:      - .*\n)+)", m.group(1), re.M)
    return [x.strip().strip("'\"") for x in re.findall(r"^      - (.*)$", pm.group(1), re.M)] if pm else []
