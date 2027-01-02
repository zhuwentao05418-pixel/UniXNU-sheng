#!/usr/bin/env python3
"""Shared library for UniXNU-sheng OTA updater, boot-switch, and boot-healthy daemon.

Uses only the Python 3 standard library so it runs natively on macOS without Homebrew.
"""
import contextlib
import hashlib
import json
import os
import pathlib
import re
import shutil
import struct
import subprocess
import tempfile
from typing import Dict, Iterator, List, Optional, Tuple


DB_DIR = pathlib.Path(os.environ.get("SHENG_OTA_DB_DIR", "/private/var/db/sheng-ota"))
CONFIG_PATH = DB_DIR / "device.conf"
ROLLBACK_NOTICE_PATH = DB_DIR / "last-rollback.json"
DEFAULT_MNT = pathlib.Path(os.environ.get("SHENG_ESP_MNT_BASE", "/private/var/run/shengesp-mnt"))

# Exact 8 notch/island/bezel properties stripped by patch_erhai_display.py
ERHAI_STRIP_KEYS = [
    (b"partially-occluded-display", b"x-partially-occluded-display", 4),
    (b"has-round-cornered-mac-display", b"x-round-cornered-mac-display", 4),
    (b"artwork-device-subtype", b"x-artwork-device-subtype", 4),
    (b"thin-bezel", b"x-thin-bezel", 4),
    (b"artwork-scale-factor", b"x-artwork-scale-factor", 4),
    (b"artwork-device-idiom", b"x-artwork-device-idiom", 4),
    (b"oled-display", b"x-oled-display", 4),
    (b"supports-burnin-mitigation", b"x-supports-burnin-mitigation", 4),
]


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            buf = f.read(1024 * 1024)
            if not buf:
                break
            h.update(buf)
    return h.hexdigest()


def load_device_config() -> Dict:
    default_cfg = {
        "github_repo": "zhuwentao05418-pixel/UniXNU-sheng",
        "github_token": "",
        "mirror_prefix": "",
        "unique_chip_id": "",
        "strip_erhai_display_keys": False,
        "boot_healthy_delay_sec": 25,
    }
    if not CONFIG_PATH.is_file():
        return default_cfg
    data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    default_cfg.update(data)
    return default_cfg


def discover_shengesp_bsd_device() -> str:
    """Locate the BSD device node (e.g. /dev/disk4) for NativeUfsEspBlock (product SHENGESP)."""
    override = os.environ.get("SHENG_ESP_DEVICE", "").strip()
    if override:
        return override

    # Primary: walk IORegistry subtree of NativeUfsEspBlock for IOMedia -> BSD Name
    proc = subprocess.run(
        ["ioreg", "-r", "-c", "NativeUfsEspBlock", "-w0"],
        capture_output=True,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout:
        matches = re.findall(r'"BSD Name"\s*=\s*"(disk\d+(?:s\d+)?)"', proc.stdout)
        if matches:
            # Prefer partition slice if present, else whole disk (4K superfloppy FAT32)
            for m in matches:
                if "s" in m:
                    return f"/dev/{m}"
            return f"/dev/{matches[0]}"

    # Fallback: query diskutil list for SHENGESP product name
    dlist = subprocess.run(["diskutil", "list"], capture_output=True, text=True)
    if dlist.returncode == 0:
        for dev in re.findall(r"(/dev/disk\d+)", dlist.stdout):
            info = subprocess.run(["diskutil", "info", dev], capture_output=True, text=True)
            if info.returncode == 0 and "SHENGESP" in info.stdout:
                return dev

    raise RuntimeError(
        "未找到 SHENGESP 块设备。请确认已刷入阶段 1 的 ShengUfs（含 NativeUfsEspBlock）内核，"
        "且未设置 boot-arg sheng-esp=0。"
    )


def _find_existing_mount(dev: str) -> Optional[pathlib.Path]:
    proc = subprocess.run(["mount"], capture_output=True, text=True)
    if proc.returncode != 0:
        return None
    for line in proc.stdout.splitlines():
        if line.startswith(dev + " on "):
            rest = line[len(dev) + 4 :]
            mnt = rest.rsplit(" (", 1)[0]
            return pathlib.Path(mnt)
    return None


@contextlib.contextmanager
def mount_esp(readonly: bool = False) -> Iterator[pathlib.Path]:
    """Safely mount shengesp FAT32, yield its mount point, then sync & unmount on exit.

    Supports SHENG_ESP_MOCK_DIR env var for offline host/CI testing without mounting real disks.
    """
    mock_dir = os.environ.get("SHENG_ESP_MOCK_DIR", "").strip()
    if mock_dir:
        p = pathlib.Path(mock_dir).resolve()
        p.mkdir(parents=True, exist_ok=True)
        yield p
        return

    dev = discover_shengesp_bsd_device()
    existing = _find_existing_mount(dev)
    if existing is not None:
        if not readonly:
            # Ensure it's writable; if mounted read-only, remount rw
            subprocess.run(["mount", "-u", "-w", str(existing)], check=False)
        try:
            yield existing
        finally:
            subprocess.run(["sync"], check=False)
        return

    DEFAULT_MNT.mkdir(parents=True, exist_ok=True)
    mnt_point = pathlib.Path(tempfile.mkdtemp(prefix="mnt-", dir=str(DEFAULT_MNT)))
    cmd = ["mount", "-t", "msdos"]
    if readonly:
        cmd += ["-o", "rdonly"]
    else:
        cmd += ["-o", "sync"]
    cmd += [dev, str(mnt_point)]
    try:
        subprocess.run(cmd, check=True)
        yield mnt_point
    finally:
        subprocess.run(["sync"], check=False)
        subprocess.run(["umount", str(mnt_point)], check=False)
        try:
            mnt_point.rmdir()
        except OSError:
            pass


# ---- boot.state (100% compatible with SharkyBootConfig.h) ----

def read_boot_state(esp_root: pathlib.Path) -> Dict[str, str]:
    st = {
        "state": "confirmed",
        "tries": "0",
        "slot": "active",
        "next": "default",
        "active_ver": "",
        "prev_ver": "",
    }
    p = esp_root / "EFI" / "UniXNU" / "boot.state"
    if not p.is_file():
        return st
    for raw in p.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip().lower()
        v = v.strip()
        if k in st:
            st[k] = v
    return st


def write_boot_state(esp_root: pathlib.Path, st: Dict[str, str]) -> None:
    unixnu_dir = esp_root / "EFI" / "UniXNU"
    unixnu_dir.mkdir(parents=True, exist_ok=True)
    lines = [
        "# UniXNU-sheng OTA Boot Guard state",
        f"state={st.get('state', 'confirmed')}",
        f"tries={st.get('tries', '0')}",
        f"slot={st.get('slot', 'active')}",
        f"next={st.get('next', 'default') or 'default'}",
    ]
    if st.get("active_ver"):
        lines.append(f"active_ver={st['active_ver']}")
    if st.get("prev_ver"):
        lines.append(f"prev_ver={st['prev_ver']}")
    content = "\n".join(lines) + "\n"
    tmp = unixnu_dir / "boot.state.tmp"
    dst = unixnu_dir / "boot.state"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write(content)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, dst)


def make_prev_unixnu_toml(active_toml_text: str) -> str:
    """Rewrite unixnu.toml Payloads/ paths to Payloads.prev/ for the fallback slot."""
    out_lines = []
    for line in active_toml_text.splitlines():
        # Match path = "Payloads/..." or initrd = "Payloads/..."
        replaced = re.sub(
            r'(\b(?:path|initrd)\s*=\s*["\'])(?:\\EFI\\UniXNU\\|/EFI/UniXNU/)?Payloads([/\\])',
            r"\1Payloads.prev\2",
            line,
        )
        out_lines.append(replaced)
    return "\n".join(out_lines) + "\n"


def update_sharky_boot_cfg_key(esp_root: pathlib.Path, key: str, value: str) -> None:
    """Update or insert a key=value line in \\sharky-boot.cfg on shengesp."""
    cfg_path = esp_root / "sharky-boot.cfg"
    lines: List[str] = []
    if cfg_path.is_file():
        lines = cfg_path.read_text(encoding="utf-8", errors="ignore").splitlines()
    else:
        lines = ["# Sharky Boot Menu configuration (Xiaomi Pad 6S Pro / sheng)", "timeout=5", "lang=zh"]

    key_l = key.lower()
    updated = False
    new_lines = []
    for line in lines:
        s = line.strip()
        if s and not s.startswith("#") and "=" in s:
            k = s.split("=", 1)[0].strip().lower()
            if k == key_l:
                if value:
                    new_lines.append(f"{key_l}={value}")
                updated = True
                continue
        new_lines.append(line)
    if not updated and value:
        new_lines.append(f"{key_l}={value}")

    tmp = esp_root / "sharky-boot.cfg.tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(new_lines) + "\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, cfg_path)


# ---- ADT binary walker & private patch engine (unique-chip-id + display keys) ----

def walk_adt(buf: bytes, off: int = 0) -> Tuple[int, List[bytes]]:
    nprops, nchildren = struct.unpack_from("<II", buf, off)
    off += 8
    names: List[bytes] = []
    for _ in range(nprops):
        nm = buf[off : off + 32].split(b"\x00", 1)[0]
        ln = struct.unpack_from("<I", buf, off + 32)[0] & 0x7FFFFFFF
        names.append(nm)
        off += 36 + ((ln + 3) & ~3)
    for _ in range(nchildren):
        off, cnames = walk_adt(buf, off)
        names.extend(cnames)
    return off, names


def _find_adt_prop(buf: bytes, name: bytes, expected_len: int) -> Optional[int]:
    key = name.ljust(32, b"\x00")
    pos = buf.find(key)
    while pos != -1:
        if pos + 36 + expected_len <= len(buf):
            plen = struct.unpack_from("<I", buf, pos + 32)[0] & 0x7FFFFFFF
            if plen == expected_len:
                return pos
        pos = buf.find(key, pos + 1)
    return None


def patch_adt_file(
    adt_path: pathlib.Path,
    unique_chip_id_hex: str = "",
    strip_erhai_display_keys: bool = False,
) -> Dict[str, object]:
    """Apply private unique-chip-id and optional display-key patches in-place and validate full ADT tree."""
    orig = adt_path.read_bytes()
    end_orig, _ = walk_adt(orig, 0)
    if end_orig != len(orig):
        raise ValueError(f"Original ADT failed structural walk: end={end_orig} != len={len(orig)}")

    buf = bytearray(orig)
    report: Dict[str, object] = {"uid_patched": False, "stripped_keys": []}

    uid = (unique_chip_id_hex or "").strip().lower()
    if uid:
        if not re.fullmatch(r"[0-9a-f]{8}", uid) or uid == "00000001":
            raise ValueError(f"Invalid private unique_chip_id: {uid!r}")
        off = _find_adt_prop(bytes(buf), b"unique-chip-id", 8)
        if off is None:
            raise ValueError("ADT missing 8-byte unique-chip-id property")
        struct.pack_into("<Q", buf, off + 36, int(uid, 16))
        report["uid_patched"] = True
        report["unique_chip_id"] = uid

    if strip_erhai_display_keys:
        stripped = []
        for old_name, new_name, plen in ERHAI_STRIP_KEYS:
            assert len(new_name) <= 31
            off = _find_adt_prop(bytes(buf), old_name, plen)
            if off is not None:
                buf[off : off + 32] = new_name.ljust(32, b"\x00")
                buf[off + 36 : off + 36 + plen] = bytes(plen)
                stripped.append(old_name.decode("ascii"))
        report["stripped_keys"] = stripped

    patched = bytes(buf)
    end_new, all_names = walk_adt(patched, 0)
    if end_new != len(orig):
        raise ValueError(f"Patched ADT failed structural walk: end={end_new} != len={len(orig)}")
    if strip_erhai_display_keys:
        for old_name, _, _ in ERHAI_STRIP_KEYS:
            if old_name in all_names:
                raise ValueError(f"ADT strip verification failed: {old_name!r} still present")

    adt_path.write_bytes(patched)
    return report
