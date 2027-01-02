#!/usr/bin/env python3
"""Host-side structural and safety-invariant verification for patched ShengUfs driver."""
import argparse
import pathlib


def verify_shengufs_driver(ufs_dir: pathlib.Path) -> None:
    rl = (ufs_dir / "RootLayout.h").read_text(encoding="utf-8")
    rc = (ufs_dir / "RootCommands.h").read_text(encoding="utf-8")
    nu = (ufs_dir / "NativeUfs.cpp").read_text(encoding="utf-8")

    # 1. RootLayout strictly selects macos and discovers shengesp without duplicates
    assert 'SHENG_ROOT_PARTITION_NAME "macos"' in rl
    assert 'espWanted[] = "shengesp"' in rl
    assert "duplicate shengesp partition" in rl
    assert "espBlocks >= 1024 && espBlocks <= 524288" in rl

    # 2. RootCommands hard-enforces non-overlap across all 3 windows (store, log, esp)
    assert "hostEspOpen (uint64_t first, uint64_t blocks)" in rc
    assert "gEspOpen && lba >= gEspFirst" in rc
    assert "!gStoreOpen && !gLogOpen && !gEspOpen" in rc
    assert rc.count("gEspOpen && first < gEspFirst + gEspBlocks") == 2

    # 3. NativeUfsEspBlock publishes bounded 4096-byte RW device named SHENGESP with FUA=true
    assert "class NativeUfsEspBlock : public IOBlockStorageDevice" in nu
    assert 'getProductString () override { return const_cast<char *> ("SHENGESP"); }' in nu
    assert "reportBlockSize (UInt64 *value) override { *value = 4096;" in nu
    assert "reportWriteProtection (bool *value) override { *value = false;" in nu
    assert "hostWrite4k (0, lba, chunk, bounce, true)" in nu
    assert 'PE_parse_boot_argn ("sheng-esp"' in nu

    print(f"PASS: ShengUfs driver invariants verified in {ufs_dir}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--ufs-dir",
        type=pathlib.Path,
        default=pathlib.Path(__file__).resolve().parents[3] / "drivers" / "ShengUfs",
    )
    args = ap.parse_args()
    verify_shengufs_driver(args.ufs_dir.resolve())
