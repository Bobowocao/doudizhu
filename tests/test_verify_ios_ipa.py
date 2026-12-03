from __future__ import annotations

import hashlib
import io
import json
import plistlib
import zipfile
from pathlib import Path

from tools.verify_ios_ipa import EXPECTED_BIN_SHA256, EXPECTED_BIN_SIZE, verify_ipa_package


def _build_synthetic_ipa(dst: Path, *, include_appex: bool = False, corrupt_bin: bool = False) -> None:
    app = "Payload/DoudizhuCounter.app/"
    info_plist = plistlib.dumps(
        {
            "CFBundleIdentifier": "com.doudizhucounter.alpha",
            "CFBundleExecutable": "DoudizhuCounter",
            "CFBundleShortVersionString": "0.1.0",
            "MinimumOSVersion": "16.0",
            "UIBackgroundModes": ["audio"],
            "NSPhotoLibraryUsageDescription": "用于用户主动导入截图识牌",
            "CFBundleURLTypes": [{"CFBundleURLSchemes": ["doudizhucounter"]}],
        }
    )
    bin_path = Path("ios/DoudizhuCounter/Resources/known_layout_v1.bin")
    meta_path = Path("ios/DoudizhuCounter/Resources/known_layout_v1_meta.json")
    bin_bytes = bin_path.read_bytes() if bin_path.is_file() else (b"\x00" * EXPECTED_BIN_SIZE)
    if corrupt_bin:
        bin_bytes = b"bad"
    meta_bytes = meta_path.read_bytes() if meta_path.is_file() else json.dumps({"rows": 45, "dim": 1280}).encode()

    # Valid arm64 Mach-O header prefix + padding > 4096 bytes
    fake_macho = b"\xcf\xfa\xed\xfe" + (b"\x00" * 5000)

    with zipfile.ZipFile(dst, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(app + "Info.plist", info_plist)
        zf.writestr(app + "DoudizhuCounter", fake_macho)
        zf.writestr(app + "known_layout_v1.bin", bin_bytes)
        zf.writestr(app + "known_layout_v1_meta.json", meta_bytes)
        if include_appex:
            zf.writestr(app + "PlugIns/ShareExtension.appex/Info.plist", info_plist)


def test_verify_ipa_passes_on_valid_ipa_and_wrapped_zip(tmp_path: Path) -> None:
    ipa_path = tmp_path / "DoudizhuCounter-Alpha-unsigned.ipa"
    _build_synthetic_ipa(ipa_path)

    res = verify_ipa_package(ipa_path)
    assert res["ok"] is True, res
    bin_check = next(c for c in res["checks"] if c["key"] == "vision_bin")
    assert hashlib.sha256(Path("ios/DoudizhuCounter/Resources/known_layout_v1.bin").read_bytes()).hexdigest() == EXPECTED_BIN_SHA256
    assert bin_check["passed"] is True

    wrapped_zip = tmp_path / "DoudizhuCounter-Alpha-unsigned-ipa.zip"
    with zipfile.ZipFile(wrapped_zip, "w") as zf:
        zf.write(ipa_path, arcname="DoudizhuCounter-Alpha-unsigned.ipa")

    res_zip = verify_ipa_package(wrapped_zip)
    assert res_zip["ok"] is True, res_zip


def test_verify_ipa_rejects_appex_or_corrupt_bin(tmp_path: Path) -> None:
    bad_appex = tmp_path / "with_appex.ipa"
    _build_synthetic_ipa(bad_appex, include_appex=True)
    res_appex = verify_ipa_package(bad_appex)
    assert res_appex["ok"] is False
    compat = next(c for c in res_appex["checks"] if c["key"] == "free_apple_id_compat")
    assert compat["passed"] is False

    bad_bin = tmp_path / "bad_bin.ipa"
    _build_synthetic_ipa(bad_bin, corrupt_bin=True)
    res_bin = verify_ipa_package(bad_bin)
    assert res_bin["ok"] is False
    vis = next(c for c in res_bin["checks"] if c["key"] == "vision_bin")
    assert vis["passed"] is False
