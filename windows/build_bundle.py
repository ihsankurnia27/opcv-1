#!/usr/bin/env python3
"""Build the reproducible Windows native server bundle from pinned components."""
# noqa: SIZE_OK - single-file stdlib-only build tool with one cohesive job: stage + zip the Windows bundle.

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
import urllib.request
import zipfile
from datetime import datetime, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
WINDOWS_DIR = REPO_ROOT / "windows"
SERVER_DIR = REPO_ROOT / "server"

COMPONENT_ORDER = ("apache", "php", "mysql", "vcredist")
REQUIRED_SERVER_ASSETS = (
    "index.php",
    "koneksi.php",
    "fbd_storage.sql",
    "test1.jpeg",
    "vendor",
    "css",
    "js",
)

EXCLUDED_DIRS = {".git", "node_modules", "uploads", "gauge_configs"}
EXCLUDED_FILES = {
    ".env",
    ".gitignore",
    ".travis.yml",
    ".browserslistrc",
    "Dockerfile",
    "docker-compose.yml",
    "docker-entrypoint-app.sh",
    "custom-php.ini",
    "package.json",
    "package-lock.json",
    "gulpfile.js",
    "phpinfo.php",
    "ua1_1.zip",
    "test1.jpeg",
    "PRO_UPGRADE.txt",
    "LICENSE",
    "README.md",
    "indexb.php",
    "indexguestb.php",
    "indexut2b.php",
    "404.html",
    "blank.html",
    "buttons.html",
    "cards.html",
    "charts.html",
    "forgot-password.html",
    "login.html",
    "register.html",
    "tables.html",
    "utilities-animation.html",
    "utilities-border.html",
    "utilities-color.html",
    "utilities-other.html",
}
EXCLUDED_GLOBS = ("*.sql", "*.md", "*.log", "*.bak*", ".env.*")
EXCLUDED_FILES_LOWER = {name.lower() for name in EXCLUDED_FILES}
RUNTIME_DIRS = ("mysql-data", "logs", "sessions", "temp", "pids", "backups")
ZIP_TIMESTAMP = (1980, 1, 1, 0, 0, 0)


class BuildError(Exception):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def load_versions(path: Path) -> dict:
    if not path.is_file():
        raise BuildError(f"versions manifest not found: {path}")
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise BuildError(f"invalid versions manifest {path}: {exc}") from exc
    version = manifest.get("bundle_version")
    if not isinstance(version, str) or not version.strip():
        raise BuildError(f"versions manifest {path} has no bundle_version")
    components = manifest.get("components")
    if not isinstance(components, dict):
        raise BuildError(f"versions manifest {path} has no components object")
    missing_sha = []
    for name in COMPONENT_ORDER:
        comp = components.get(name)
        if not isinstance(comp, dict):
            raise BuildError(f"versions manifest {path} is missing component '{name}'")
        if not comp.get("url"):
            raise BuildError(f"versions manifest {path} is missing url for component '{name}'")
        sha = comp.get("sha256")
        if not isinstance(sha, str) or not sha.strip():
            missing_sha.append(name)
        elif len(sha) != 64 or any(c not in "0123456789abcdefABCDEF" for c in sha):
            raise BuildError(f"versions manifest {path} has invalid sha256 for component '{name}': {sha!r}")
    if missing_sha:
        raise BuildError(
            "refusing to build: missing sha256 for component(s): " + ", ".join(missing_sha)
        )
    return manifest


def cache_filename(name: str, component: dict) -> str:
    explicit = component.get("filename")
    if explicit:
        return str(explicit)
    basename = os.path.basename(urllib.parse.urlparse(component["url"]).path)
    if not basename:
        raise BuildError(f"cannot derive cache filename for component '{name}'")
    return basename


def download(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    part = dest.with_name(dest.name + ".part")
    request = urllib.request.Request(url, headers={"User-Agent": "uvls-windows-build/1.0"})
    try:
        with urllib.request.urlopen(request, timeout=120) as response, part.open("wb") as out:
            total = int(response.headers.get("Content-Length") or 0)
            received = 0
            next_report = 25 * 1024 * 1024
            while True:
                chunk = response.read(1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)
                received += len(chunk)
                if total and received >= next_report:
                    print(f"  downloaded {received // (1024 * 1024)} MiB / {total // (1024 * 1024)} MiB")
                    next_report += 25 * 1024 * 1024
        part.replace(dest)
    except Exception as exc:
        part.unlink(missing_ok=True)
        raise BuildError(f"download failed for {url}: {exc}") from exc
    if total and received != total:
        dest.unlink(missing_ok=True)
        raise BuildError(f"incomplete download for {url}: expected {total} bytes, got {received}")


def ensure_components(components: dict, cache_dir: Path) -> dict:
    cache_dir.mkdir(parents=True, exist_ok=True)
    resolved = {}
    for name in COMPONENT_ORDER:
        comp = components[name]
        dest = cache_dir / cache_filename(name, comp)
        if not dest.is_file():
            print(f"downloading {name}: {comp['url']}")
            download(comp["url"], dest)
        else:
            print(f"using cached {name}: {dest}")
        expected = comp["sha256"].lower()
        actual = sha256_file(dest)
        if actual != expected:
            raise BuildError(
                f"checksum mismatch for component '{name}' ({dest.name}): "
                f"expected {expected}, actual {actual}"
            )
        print(f"verified {name}: {actual} ({dest.stat().st_size} bytes)")
        resolved[name] = dest
    return resolved


def validate_server_assets() -> None:
    missing = [name for name in REQUIRED_SERVER_ASSETS if not (SERVER_DIR / name).exists()]
    if missing:
        raise BuildError("missing required server assets: " + ", ".join(missing))


def validate_bundle_inputs() -> None:
    scripts_dir = WINDOWS_DIR / "scripts"
    templates_dir = WINDOWS_DIR / "templates"
    wrappers_dir = WINDOWS_DIR / "wrappers"
    readme = WINDOWS_DIR / "README.md"
    missing = []
    if not scripts_dir.is_dir() or not any(scripts_dir.glob("*.ps1")):
        missing.append("windows/scripts/*.ps1")
    if not templates_dir.is_dir():
        missing.append("windows/templates/")
    if not wrappers_dir.is_dir() or not any(wrappers_dir.glob("*.cmd")):
        missing.append("windows/wrappers/*.cmd")
    if not readme.is_file():
        missing.append("windows/README.md")
    if missing:
        raise BuildError("missing bundle inputs (produced by later build steps): " + ", ".join(missing))


def is_excluded_dir(name: str) -> bool:
    return name.lower() in EXCLUDED_DIRS


def is_excluded_file(name: str) -> bool:
    lower = name.lower()
    if lower in EXCLUDED_FILES_LOWER:
        return True
    return any(fnmatch.fnmatch(lower, pattern) for pattern in EXCLUDED_GLOBS)


def stage_app(stage: Path) -> None:
    # app/uploads and app/gauge_configs are intentionally absent: install.ps1
    # creates them at install time and the bundle assertions forbid them.
    app_dir = stage / "app"
    app_dir.mkdir(parents=True, exist_ok=True)
    for current, dirnames, filenames in os.walk(SERVER_DIR):
        dirnames[:] = [d for d in sorted(dirnames) if not is_excluded_dir(d)]
        rel_dir = Path(current).relative_to(SERVER_DIR)
        for filename in sorted(filenames):
            if is_excluded_file(filename):
                continue
            src = Path(current) / filename
            dst = app_dir / rel_dir / filename
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)


def extract_component(archive: Path, stage: Path, dest_name: str, root_prefix: str) -> None:
    dest_dir = stage / dest_name
    dest_dir.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive) as zf:
        names = zf.namelist()
        if root_prefix:
            prefix = root_prefix.rstrip("/") + "/"
            if not any(name.startswith(prefix) for name in names):
                raise BuildError(f"archive {archive.name} has no '{prefix}' root entry")
        for info in zf.infolist():
            if info.is_dir():
                continue
            name = info.filename
            if root_prefix:
                prefix = root_prefix.rstrip("/") + "/"
                if not name.startswith(prefix):
                    continue
                name = name[len(prefix):]
            rel = Path(*[part for part in name.split("/") if part not in ("", ".")])
            if not rel.parts or ".." in rel.parts:
                raise BuildError(f"unsafe archive member {info.filename!r} in {archive.name}")
            dst = dest_dir / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(info) as src, dst.open("wb") as out:
                shutil.copyfileobj(src, out, 1024 * 1024)


def stage_scripts(stage: Path) -> None:
    scripts_dst = stage / "scripts"
    scripts_dst.mkdir(parents=True, exist_ok=True)
    for path in sorted((WINDOWS_DIR / "scripts").iterdir()):
        if path.is_file():
            shutil.copy2(path, scripts_dst / path.name)
    (scripts_dst / "sql").mkdir(parents=True, exist_ok=True)
    shutil.copy2(SERVER_DIR / "fbd_storage.sql", scripts_dst / "sql" / "fbd_storage.sql")
    fixtures = scripts_dst / "fixtures"
    fixtures.mkdir(parents=True, exist_ok=True)
    shutil.copy2(SERVER_DIR / "test1.jpeg", fixtures / "gauge.jpg")
    templates_dst = scripts_dst / "templates"
    templates_dst.mkdir(parents=True, exist_ok=True)
    shutil.copytree(WINDOWS_DIR / "templates", templates_dst, dirs_exist_ok=True)


def stage_layout(stage: Path, components: dict, component_files: dict, manifest: dict) -> None:
    stage_app(stage)
    extract_component(
        component_files["apache"],
        stage,
        "apache",
        components["apache"].get("archive_root", "Apache24"),
    )
    extract_component(component_files["php"], stage, "php", components["php"].get("archive_root", ""))
    lookup = components["mysql"].get("archive_root", "mysql-8.4.13.1-winx64")
    extract_component(component_files["mysql"], stage, "mysql", lookup)
    stage_scripts(stage)

    (stage / "config").mkdir(parents=True, exist_ok=True)
    for name in RUNTIME_DIRS:
        (stage / "runtime" / name).mkdir(parents=True, exist_ok=True)
    installer_dir = stage / "installer"
    installer_dir.mkdir(parents=True, exist_ok=True)
    shutil.copy2(component_files["vcredist"], installer_dir / "vc_redist.x64.exe")
    for wrapper in sorted((WINDOWS_DIR / "wrappers").glob("*.cmd")):
        shutil.copy2(wrapper, stage / wrapper.name)
    shutil.copy2(WINDOWS_DIR / "README.md", stage / "README.md")
    write_version_file(stage, manifest, components)


def git_head() -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(REPO_ROOT), "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            check=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return "unknown"
    return result.stdout.strip() or "unknown"


def write_version_file(stage: Path, manifest: dict, components: dict) -> None:
    lines = [
        "UVLS Windows Server Bundle",
        f"bundle_version: {manifest['bundle_version']}",
        f"build_utc: {datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')}",
        f"git_head: {git_head()}",
        "",
        "components:",
    ]
    for name in COMPONENT_ORDER:
        comp = components[name]
        lines.append(f"- {name}")
        lines.append(f"  name: {comp.get('name', name)}")
        lines.append(f"  url: {comp['url']}")
        lines.append(f"  sha256: {comp['sha256'].lower()}")
    (stage / "VERSION.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")


def add_file_to_zip(zf: zipfile.ZipFile, path: Path, arcname: str) -> None:
    info = zipfile.ZipInfo(arcname, date_time=ZIP_TIMESTAMP)
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = 0o644 << 16
    with path.open("rb") as src, zf.open(info, "w") as dst:
        shutil.copyfileobj(src, dst, 1024 * 1024)


def add_dir_to_zip(zf: zipfile.ZipFile, arcname: str) -> None:
    info = zipfile.ZipInfo(arcname.rstrip("/") + "/", date_time=ZIP_TIMESTAMP)
    info.compress_type = zipfile.ZIP_STORED
    info.external_attr = (0o40755 << 16) | 0x10
    zf.writestr(info, b"")


def build_zip(stage: Path, zip_path: Path) -> int:
    files = []
    for current, dirnames, filenames in os.walk(stage):
        dirnames.sort()
        for filename in sorted(filenames):
            full = Path(current) / filename
            rel = full.relative_to(stage).as_posix()
            files.append((rel, full))
    files.sort(key=lambda item: item[0])

    empty_dirs = []
    for current, dirnames, filenames in os.walk(stage):
        if not dirnames and not filenames and Path(current) != stage:
            empty_dirs.append(Path(current).relative_to(stage).as_posix())
    empty_dirs.sort()

    tmp_zip = zip_path.with_name(zip_path.name + ".tmp")
    try:
        with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for rel_dir in empty_dirs:
                add_dir_to_zip(zf, rel_dir)
            for arcname, full in files:
                add_file_to_zip(zf, full, arcname)
        tmp_zip.replace(zip_path)
    except Exception:
        tmp_zip.unlink(missing_ok=True)
        raise
    return len(files)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Build the Windows native server bundle.")
    parser.add_argument("--out-dir", default=None, help="Output directory (default: dist)")
    parser.add_argument("--cache-dir", default=None, help="Download cache (default: windows/.cache)")
    parser.add_argument("--versions", default=None, help="Versions manifest (default: windows/versions.json)")
    args = parser.parse_args(argv)

    out_dir = REPO_ROOT / "dist" if args.out_dir is None else Path(args.out_dir)
    cache_dir = REPO_ROOT / "windows" / ".cache" if args.cache_dir is None else Path(args.cache_dir)
    versions_path = REPO_ROOT / "windows" / "versions.json" if args.versions is None else Path(args.versions)

    try:
        manifest = load_versions(versions_path)
        components = manifest["components"]
        validate_server_assets()
        component_files = ensure_components(components, cache_dir)
        validate_bundle_inputs()

        out_dir.mkdir(parents=True, exist_ok=True)
        stage_parent = Path(tempfile.mkdtemp(prefix=".uvls-stage-", dir=out_dir))
        try:
            stage = stage_parent / "bundle"
            stage.mkdir()
            stage_layout(stage, components, component_files, manifest)
            bundle_name = f"uvls-windows-{manifest['bundle_version']}.zip"
            zip_path = out_dir / bundle_name
            file_count = build_zip(stage, zip_path)
        finally:
            shutil.rmtree(stage_parent, ignore_errors=True)

        digest = sha256_file(zip_path)
        sha_path = zip_path.with_name(zip_path.name + ".sha256")
        sha_path.write_text(f"{digest}  {zip_path.name}\n", encoding="utf-8")
        print(f"bundle: {zip_path.resolve()}")
        print(f"bytes: {zip_path.stat().st_size}")
        print(f"files: {file_count}")
        print(f"sha256: {digest}")
        print(f"checksum file: {sha_path.resolve()}")
        return 0
    except BuildError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
