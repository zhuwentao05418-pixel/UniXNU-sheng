#!/usr/bin/env python3
"""Build a UniXNU-sheng OTA release archive and manifest.json from payload.img or an EFI directory."""
import argparse
import datetime
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tarfile
import tempfile


REQUIRED_PAYLOAD_FILES = [
    "kernel.macho",
    "kernel.macho.adt",
    "kernel.macho.gpuaddon",
    "kernel.macho.trustcache",
    "kernel.macho.vroot",
    "scratch-data.img",
]


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def extract_from_payload_img(payload_img: pathlib.Path, dst_efi: pathlib.Path) -> None:
    dst_efi.mkdir(parents=True, exist_ok=True)
    mcopy = shutil.which("mcopy")
    if mcopy:
        subprocess.run(
            [mcopy, "-s", "-o", "-i", str(payload_img), "::/EFI/UniXNU", str(dst_efi)],
            check=True,
        )
        return
    raise RuntimeError("mcopy (mtools) is required to extract payload.img; pass --efi-dir instead if already extracted")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    src = ap.add_mutually_exclusive_group(required=True)
    src.add_argument("--payload-img", type=pathlib.Path, help="Path to UniXNU payload.img (FAT32)")
    src.add_argument("--efi-dir", type=pathlib.Path, help="Path to directory containing EFI/UniXNU or UniXNU")
    ap.add_argument("--version", required=True, help="Release version tag (e.g. 2027.01.02-abc1234)")
    ap.add_argument("--commit", default="unknown", help="Git commit SHA of UniXNU-sheng")
    ap.add_argument("--os-profile", default="macos-27.3-26C5035r", help="Target Apple OS profile")
    ap.add_argument("--changelog", default="", help="Optional release notes")
    ap.add_argument("--repo", default="zhuwentao05418-pixel/UniXNU-sheng", help="GitHub owner/repo")
    ap.add_argument("--out-dir", required=True, type=pathlib.Path, help="Output directory for archive and manifest.json")
    args = ap.parse_args()

    out_dir = args.out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory() as td:
        tdp = pathlib.Path(td)
        if args.payload_img:
            efi_root = tdp / "EFI"
            extract_from_payload_img(args.payload_img.resolve(), efi_root)
            unixnu_dir = efi_root / "UniXNU"
        else:
            cand1 = args.efi_dir.resolve() / "EFI" / "UniXNU"
            cand2 = args.efi_dir.resolve() / "UniXNU"
            unixnu_dir = cand1 if cand1.is_dir() else cand2

        toml_path = unixnu_dir / "unixnu.toml"
        payloads_dir = unixnu_dir / "Payloads"
        if not toml_path.is_file() or not payloads_dir.is_dir():
            raise SystemExit(f"Invalid UniXNU directory: missing unixnu.toml or Payloads/ in {unixnu_dir}")

        for req in REQUIRED_PAYLOAD_FILES:
            if not (payloads_dir / req).is_file():
                raise SystemExit(f"Missing required payload file: {payloads_dir / req}")

        files_meta = {}
        stage_root = tdp / "ota-stage"
        (stage_root / "Payloads").mkdir(parents=True)

        shutil.copy2(toml_path, stage_root / "unixnu.toml")
        files_meta["unixnu.toml"] = {
            "size": (stage_root / "unixnu.toml").stat().st_size,
            "sha256": sha256_file(stage_root / "unixnu.toml"),
        }

        total_payload_bytes = (stage_root / "unixnu.toml").stat().st_size
        for p in sorted(payloads_dir.iterdir()):
            if not p.is_file():
                continue
            dst = stage_root / "Payloads" / p.name
            shutil.copy2(p, dst)
            sz = dst.stat().st_size
            total_payload_bytes += sz
            files_meta[f"Payloads/{p.name}"] = {
                "size": sz,
                "sha256": sha256_file(dst),
            }

        vroot_sha = files_meta["Payloads/kernel.macho.vroot"]["sha256"]
        archive_name = f"sheng-ota-{args.version}.tar.gz"
        archive_path = out_dir / archive_name

        # Deterministic gzipped tarball readable natively by macOS tar/Python with zero extra tools
        with tarfile.open(archive_path, "w:gz", compresslevel=6) as tf:
            for rel in sorted(files_meta.keys()):
                tf.add(stage_root / rel, arcname=rel)

        archive_sha = sha256_file(archive_path)
        archive_size = archive_path.stat().st_size

        manifest = {
            "schema": 1,
            "device": "sheng",
            "version": args.version,
            "commit": args.commit,
            "os_profile": args.os_profile,
            "published_at": datetime.datetime.utcnow().replace(microsecond=0).isoformat() + "Z",
            "vroot_sha256": vroot_sha,
            "total_uncompressed_bytes": total_payload_bytes,
            "archive": {
                "filename": archive_name,
                "size": archive_size,
                "sha256": archive_sha,
                "url": f"https://github.com/{args.repo}/releases/download/ota-{args.version}/{archive_name}",
            },
            "changelog": args.changelog or f"UniXNU-sheng OTA build {args.version} ({args.commit[:12]})",
            "files": files_meta,
        }

        manifest_path = out_dir / "manifest.json"
        manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"OK: {archive_path} ({archive_size} bytes, sha256={archive_sha})")
        print(f"OK: {manifest_path} (vroot_sha256={vroot_sha})")


if __name__ == "__main__":
    main()
