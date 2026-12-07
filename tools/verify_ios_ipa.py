from __future__ import annotations

import argparse
import hashlib
import io
import json
import plistlib
import sys
import zipfile
from pathlib import Path
from typing import Any

EXPECTED_BUNDLE_ID = "com.doudizhucounter.alpha"
EXPECTED_URL_SCHEME = "doudizhucounter"
EXPECTED_BIN_SIZE = 230400
EXPECTED_BIN_SHA256 = "6a2d568da27ce858f90e5bc6b6ce3c16a786424d9f93ae0812872c5b07953754"
VALID_MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce",  # MH_MAGIC
    b"\xce\xfa\xed\xfe",  # MH_CIGAM
    b"\xfe\xed\xfa\xcf",  # MH_MAGIC_64
    b"\xcf\xfa\xed\xfe",  # MH_CIGAM_64 (arm64 little-endian on disk)
    b"\xca\xfe\xba\xbe",  # FAT_MAGIC
    b"\xbe\xba\xfe\xca",  # FAT_CIGAM
}


def _open_ipa_zip(path: Path) -> tuple[zipfile.ZipFile, str]:
    """Open either an .ipa directly or a GitHub Actions .zip containing an .ipa."""
    if not path.is_file():
        raise FileNotFoundError(f"未找到安装包文件: {path}")

    outer = zipfile.ZipFile(path, "r")
    names = outer.namelist()
    if any(name.startswith("Payload/") for name in names):
        return outer, str(path)

    ipa_candidates = [name for name in names if name.lower().endswith(".ipa")]
    if not ipa_candidates:
        outer.close()
        raise ValueError(f"压缩包中既无 Payload/ 也无 .ipa 文件: {path}")

    ipa_name = ipa_candidates[0]
    ipa_bytes = outer.read(ipa_name)
    outer.close()
    return zipfile.ZipFile(io.BytesIO(ipa_bytes), "r"), f"{path}::{ipa_name}"


def verify_ipa_package(path: str | Path) -> dict[str, Any]:
    """Verify .ipa or GitHub Actions .zip integrity and free Apple ID compatibility."""
    target = Path(path)
    checks: list[dict[str, Any]] = []

    def add_check(key: str, title: str, passed: bool, detail: str) -> None:
        checks.append({"key": key, "title": title, "passed": passed, "detail": detail})

    try:
        zf, resolved_source = _open_ipa_zip(target)
    except Exception as exc:
        return {
            "ok": False,
            "source": str(target),
            "checks": [
                {
                    "key": "archive_open",
                    "title": "打开安装包归档",
                    "passed": False,
                    "detail": str(exc),
                }
            ],
        }

    with zf:
        names = zf.namelist()
        bad_member = zf.testzip()
        add_check(
            "zip_integrity",
            "ZIP 归档 CRC 完整性",
            bad_member is None,
            "归档损坏成员: " + str(bad_member) if bad_member else f"共 {len(names)} 个条目，CRC 全部通过",
        )

        app_prefixes = sorted(
            {
                "/".join(n.split("/")[:2]) + "/"
                for n in names
                if n.startswith("Payload/") and ".app/" in n and len(n.split("/")) >= 2
            }
        )
        preferred_prefix = "Payload/DoudizhuCounter.app/"
        app_prefix = preferred_prefix if preferred_prefix in app_prefixes else (app_prefixes[0] if app_prefixes else "")
        add_check(
            "payload_app",
            "Payload .app 目录存在",
            app_prefix == preferred_prefix,
            f"找到应用目录: {app_prefix}" if app_prefix else "缺少 Payload/DoudizhuCounter.app/",
        )

        plist_data: dict[str, Any] = {}
        info_path = f"{app_prefix}Info.plist"
        if app_prefix and info_path in names:
            try:
                plist_data = plistlib.loads(zf.read(info_path))
                add_check("info_plist_parse", "解析 Info.plist", isinstance(plist_data, dict), "Info.plist 解析成功")
            except Exception as exc:
                add_check("info_plist_parse", "解析 Info.plist", False, f"解析失败: {exc}")
        else:
            add_check("info_plist_parse", "解析 Info.plist", False, f"缺少 {info_path}")

        # Verify Mach-O executable
        exe_name = str(plist_data.get("CFBundleExecutable") or "DoudizhuCounter")
        exe_path = f"{app_prefix}{exe_name}"
        if app_prefix and exe_path in names:
            exe_bytes = zf.read(exe_path)
            magic = exe_bytes[:4]
            is_macho = len(exe_bytes) > 4096 and magic in VALID_MACHO_MAGICS
            add_check(
                "macho_binary",
                "可执行 Mach-O 主程序",
                is_macho,
                f"{exe_path} 大小 {len(exe_bytes)} 字节, magic={magic.hex()}",
            )
        else:
            add_check("macho_binary", "可执行 Mach-O 主程序", False, f"缺少可执行文件 {exe_path}")

        # Verify Info.plist fields required by Alpha v0.1 & PiP
        bundle_id = plist_data.get("CFBundleIdentifier")
        short_ver = plist_data.get("CFBundleShortVersionString")
        min_os = plist_data.get("MinimumOSVersion")
        bg_modes = plist_data.get("UIBackgroundModes") or []
        photo_desc = str(plist_data.get("NSPhotoLibraryUsageDescription") or "").strip()
        url_types = plist_data.get("CFBundleURLTypes") or []
        schemes = [
            s
            for entry in url_types
            if isinstance(entry, dict)
            for s in (entry.get("CFBundleURLSchemes") or [])
        ]

        add_check(
            "bundle_id",
            "Bundle Identifier 与版本",
            bundle_id == EXPECTED_BUNDLE_ID and bool(short_ver),
            f"CFBundleIdentifier={bundle_id}, ShortVersion={short_ver}, MinimumOSVersion={min_os}",
        )
        add_check(
            "pip_background_audio",
            "画中画后台音频权限 (UIBackgroundModes: audio)",
            isinstance(bg_modes, list) and "audio" in bg_modes,
            f"UIBackgroundModes={bg_modes}",
        )
        add_check(
            "photo_library_desc",
            "相册权限文案 (NSPhotoLibraryUsageDescription)",
            len(photo_desc) > 0,
            photo_desc if photo_desc else "缺失 NSPhotoLibraryUsageDescription",
        )
        add_check(
            "url_scheme",
            "自定义 URL Scheme (doudizhucounter)",
            EXPECTED_URL_SCHEME in schemes,
            f"CFBundleURLSchemes={schemes}",
        )

        # Verify known_layout_v1 vision resources
        bin_path = f"{app_prefix}known_layout_v1.bin"
        meta_path = f"{app_prefix}known_layout_v1_meta.json"
        if bin_path in names:
            bin_bytes = zf.read(bin_path)
            bin_sha = hashlib.sha256(bin_bytes).hexdigest()
            bin_ok = len(bin_bytes) == EXPECTED_BIN_SIZE and bin_sha == EXPECTED_BIN_SHA256
            add_check(
                "vision_bin",
                "纯 Swift 视觉模板二进制 known_layout_v1.bin",
                bin_ok,
                f"size={len(bin_bytes)}, sha256={bin_sha}",
            )
        else:
            add_check("vision_bin", "纯 Swift 视觉模板二进制 known_layout_v1.bin", False, f"缺少 {bin_path}")

        if meta_path in names:
            try:
                meta = json.loads(zf.read(meta_path).decode("utf-8"))
                meta_ok = int(meta.get("dim", 0)) == 1280 and int(meta.get("rows", 0)) > 0
                add_check(
                    "vision_meta",
                    "视觉模板元数据 known_layout_v1_meta.json",
                    meta_ok,
                    f"rows={meta.get('rows')}, dim={meta.get('dim')}",
                )
            except Exception as exc:
                add_check("vision_meta", "视觉模板元数据 known_layout_v1_meta.json", False, f"JSON 解析失败: {exc}")
        else:
            add_check("vision_meta", "视觉模板元数据 known_layout_v1_meta.json", False, f"缺少 {meta_path}")

        # Verify DouZero ResNet (v5.7) compiled CoreML resources inside app bundle
        expected_resnet_models = [
            "DouZeroResNet_landlord",
            "DouZeroResNet_landlord_up",
            "DouZeroResNet_landlord_down",
        ]
        manifest_candidates = [
            n for n in names
            if n.startswith(app_prefix) and n.endswith("douzero_resnet_manifest.json")
        ]
        manifest_models: dict[str, dict] = {}
        manifest_err: str | None = None
        if manifest_candidates:
            try:
                manifest_obj = json.loads(zf.read(manifest_candidates[0]).decode("utf-8"))
                models_list = manifest_obj.get("models") or []
                if len(models_list) != 3:
                    manifest_err = f"manifest models 数量异常: {len(models_list)}"
                for item in models_list:
                    manifest_models[str(item.get("role"))] = item
            except Exception as exc:
                manifest_err = f"manifest 解析失败: {exc}"
        else:
            manifest_err = "缺少 douzero_resnet_manifest.json"

        missing_weights: list[str] = []
        invalid_weights: list[str] = []
        total_weight_bytes = 0
        for model_name in expected_resnet_models:
            mc_marker = f"{model_name}.mlmodelc/"
            mc_files = [
                n for n in names
                if n.startswith(app_prefix) and mc_marker in n and not n.endswith("/")
            ]
            if not mc_files:
                missing_weights.append(f"{model_name}.mlmodelc")
                continue
            dir_bytes = sum(zf.getinfo(n).file_size for n in mc_files)
            total_weight_bytes += dir_bytes
            has_coreml_payload = any(
                n.endswith("model.espresso.net")
                or n.endswith("model.espresso.weights")
                or n.endswith("coremldata.bin")
                for n in mc_files
            )
            if not has_coreml_payload or dir_bytes < 5_000_000:
                invalid_weights.append(
                    f"{model_name}.mlmodelc(files={len(mc_files)}, bytes={dir_bytes})"
                )

        weights_ok = (manifest_err is None) and (len(missing_weights) == 0) and (len(invalid_weights) == 0)
        weights_detail = (
            f"3 组 DouZeroResNet CoreML (.mlmodelc) 齐全 ({total_weight_bytes} 字节, manifest=3 模型)"
            if weights_ok
            else f"manifest={manifest_err}, missing={missing_weights}, invalid={invalid_weights}"
        )
        add_check(
            "douzero_weights",
            "DouZero ResNet (v5.7) 3 角色 CoreML fp16 权重资源",
            weights_ok,
            weights_detail,
        )

        # Verify CardRankCNN anti-VFX CoreML model & manifest
        cnn_mc_marker = "CardRankCNN.mlmodelc/"
        cnn_mc_files = [
            n for n in names
            if n.startswith(app_prefix) and cnn_mc_marker in n and not n.endswith("/")
        ]
        cnn_manifest_candidates = [
            n for n in names
            if n.startswith(app_prefix) and n.endswith("card_vision_cnn_manifest.json")
        ]
        cnn_err: str | None = None
        cnn_manifest_info = ""
        if not cnn_mc_files:
            cnn_err = "缺少 CardRankCNN.mlmodelc"
        else:
            cnn_bytes = sum(zf.getinfo(n).file_size for n in cnn_mc_files)
            has_cnn_payload = any(
                n.endswith("model.espresso.net")
                or n.endswith("model.espresso.weights")
                or n.endswith("coremldata.bin")
                for n in cnn_mc_files
            )
            if not has_cnn_payload or cnn_bytes < 50_000 or cnn_bytes > 2_200_000:
                cnn_err = f"CardRankCNN.mlmodelc 异常(files={len(cnn_mc_files)}, bytes={cnn_bytes})"
            else:
                cnn_manifest_info = f"{cnn_bytes} 字节"

        if cnn_err is None:
            if not cnn_manifest_candidates:
                cnn_err = "缺少 card_vision_cnn_manifest.json"
            else:
                try:
                    c_manifest = json.loads(zf.read(cnn_manifest_candidates[0]).decode("utf-8"))
                    if int(c_manifest.get("num_classes", 0)) != 16:
                        cnn_err = f"num_classes 异常: {c_manifest.get('num_classes')}"
                    else:
                        cnn_manifest_info += f", 16类, params={c_manifest.get('param_count')}"
                except Exception as exc:
                    cnn_err = f"manifest 解析失败: {exc}"

        add_check(
            "card_vision_cnn",
            "抗特效双引擎视觉 CoreML CNN 资源 (CardRankCNN.mlmodelc)",
            cnn_err is None,
            f"CardRankCNN.mlmodelc 完整 ({cnn_manifest_info})" if cnn_err is None else cnn_err,
        )

        # Verify DouZero-WP (kwai) 3-role fp16 binary weights + manifest inside app bundle
        wp_expected_files = {
            "douzero_wp_landlord.bin": (2922820, "6b16cce449e0125a2a7108ceb121e26bed2f93eb2b9e1b9b7aec90de7db9f8c3"),
            "douzero_wp_landlord_up.bin": (3036484, "0836dd57eb6fe9722a4788eb700ee9d0b7c8328ebb17bce44da33b7b9d2e76b4"),
            "douzero_wp_landlord_down.bin": (3036484, "ad2e8929d28c6110adea26320a7ee5bf3b962455ae05223898040f342a6b9b59"),
        }
        wp_missing: list[str] = []
        wp_invalid: list[str] = []
        wp_total_bytes = 0
        for fname, (exp_sz, exp_sha) in wp_expected_files.items():
            matched = [n for n in names if n.startswith(app_prefix) and n.endswith(f"/{fname}")]
            if not matched:
                wp_missing.append(fname)
                continue
            raw_wp = zf.read(matched[0])
            wp_total_bytes += len(raw_wp)
            sha = hashlib.sha256(raw_wp).hexdigest()
            if len(raw_wp) != exp_sz or sha != exp_sha:
                wp_invalid.append(f"{fname}(sz={len(raw_wp)},sha={sha[:12]})")
        wp_manifest_ok = any(n.startswith(app_prefix) and n.endswith("/douzero_weights_manifest.json") for n in names)
        wp_ok = (len(wp_missing) == 0) and (len(wp_invalid) == 0) and wp_manifest_ok
        add_check(
            "douzero_wp_weights",
            "DouZero-WP 3 角色 Accelerate fp16 强攻主脑权重",
            wp_ok,
            f"3 组 WP .bin 齐全 ({wp_total_bytes} 字节, manifest={'有' if wp_manifest_ok else '缺'})"
            if wp_ok
            else f"missing={wp_missing}, invalid={wp_invalid}, manifest={wp_manifest_ok}",
        )

        # Verify ReplayKit BroadcastUploadExtension (.appex), lightweight vision isolation, and loopback ATS networking (App Group optional for free Apple ID signing)
        ext_prefix = f"{app_prefix}PlugIns/BroadcastUploadExtension.appex/" if app_prefix else ""
        ext_info_path = f"{ext_prefix}Info.plist"
        ext_exists = bool(ext_prefix) and (ext_info_path in names)

        ext_plist: dict = {}
        ext_macho_ok = False
        ext_point_ok = False
        ext_process_mode_ok = False
        ext_principal_ok = False
        ext_tpl_ok = False
        ext_heavy_models: list[str] = []
        main_app_group = str(plist_data.get("AppGroupIdentifier") or "").strip() if isinstance(plist_data, dict) else ""
        ext_app_group = ""

        def _has_local_networking(pl: dict) -> bool:
            ats = pl.get("NSAppTransportSecurity")
            return (
                isinstance(ats, dict)
                and bool(ats.get("NSAllowsLocalNetworking"))
                and bool(ats.get("NSAllowsArbitraryLoads"))
            )

        main_local_net_ok = isinstance(plist_data, dict) and _has_local_networking(plist_data)
        ext_local_net_ok = False

        if ext_exists:
            try:
                ext_plist = plistlib.loads(zf.read(ext_info_path))
                if isinstance(ext_plist, dict):
                    ext_exe = str(ext_plist.get("CFBundleExecutable") or "BroadcastUploadExtension")
                    ext_exe_path = f"{ext_prefix}{ext_exe}"
                    if ext_exe_path in names:
                        ext_bytes = zf.read(ext_exe_path)
                        ext_macho_ok = len(ext_bytes) > 4096 and ext_bytes[:4] in VALID_MACHO_MAGICS
                    ns_ext = ext_plist.get("NSExtension") or {}
                    if isinstance(ns_ext, dict):
                        ext_point_ok = ns_ext.get("NSExtensionPointIdentifier") == "com.apple.broadcast-services-upload"
                        ext_process_mode_ok = ns_ext.get("RPBroadcastProcessMode") == "RPBroadcastProcessModeSampleBuffer"
                        principal_cls = str(ns_ext.get("NSExtensionPrincipalClass") or "")
                        ext_principal_ok = principal_cls.endswith(".SampleHandler")
                    ext_app_group = str(ext_plist.get("AppGroupIdentifier") or "").strip()
                    ext_local_net_ok = _has_local_networking(ext_plist)
            except Exception:
                ext_plist = {}

            ext_tpl_path = f"{ext_prefix}known_layout_v1.bin"
            ext_tpl_ok = (ext_tpl_path in names) and (zf.getinfo(ext_tpl_path).file_size > 1000)
            ext_heavy_models = [
                n
                for n in names
                if n.startswith(ext_prefix)
                and (".mlmodelc" in n or "douzero_wp_" in n)
            ]

        loopback_ats_ok = main_local_net_ok and ext_local_net_ok
        ext_all_ok = (
            ext_exists
            and ext_macho_ok
            and ext_point_ok
            and ext_process_mode_ok
            and ext_principal_ok
            and ext_tpl_ok
            and (len(ext_heavy_models) == 0)
            and loopback_ats_ok
        )
        add_check(
            "broadcast_extension_and_loopback",
            "ReplayKit 录屏扩展与轻量视觉隔离及 127.0.0.1 UDP 回环放行（兼容免费签名）",
            ext_all_ok,
            (
                f"ext_exists={ext_exists}, macho={ext_macho_ok}, point={ext_point_ok}, "
                f"sample_mode={ext_process_mode_ok}, principal={ext_principal_ok}, tpl_bin={ext_tpl_ok}, "
                f"heavy_models={len(ext_heavy_models)}, local_net={main_local_net_ok}/{ext_local_net_ok}, "
                f"app_group_fallback={main_app_group or '-'}/{ext_app_group or '-'}"
            ),
        )

    all_ok = all(item["passed"] for item in checks)
    return {
        "ok": all_ok,
        "source": resolved_source,
        "archive_size_bytes": target.stat().st_size,
        "checks": checks,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="核验 iOS Alpha .ipa 或 GitHub Actions .zip 安装包完整性")
    parser.add_argument("package", help=".ipa 或包含 .ipa 的 .zip 文件路径")
    parser.add_argument("--json", action="store_true", help="仅输出完整 JSON 报告")
    args = parser.parse_args(argv)

    result = verify_ipa_package(args.package)
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        status_label = "通过" if result["ok"] else "失败"
        print(f"=== iOS IPA 完整性与免费签名兼容性核验: {status_label} ===")
        print(f"来源: {result.get('source')}")
        if "archive_size_bytes" in result:
            print(f"文件大小: {result['archive_size_bytes']} 字节")
        for item in result["checks"]:
            mark = "[PASS]" if item["passed"] else "[FAIL]"
            print(f"{mark} {item['title']}: {item['detail']}")
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
