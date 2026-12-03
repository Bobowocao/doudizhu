# iPhone 15 Alpha v0.1 真机安装与首次测试操作手册

## 1. 云端构建产物与本地完整性校验

- **GitHub 仓库**：`https://github.com/Bobowocao/doudizhu`（私有仓库）
- **构建提交**：`9206b7a`（GitHub Actions `macos-15` 已于 5 分 25 秒内绿色通过）
- **云端产物**：`DoudizhuCounter-Alpha-unsigned-ipa`（约 `307 KB`）

### 下载与本地逐字节核验命令

1. 打开浏览器访问 `https://github.com/Bobowocao/doudizhu/actions`，进入提交 `9206b7a` 对应的绿色构建详情页，在页面底部 **Artifacts** 点击下载 `DoudizhuCounter-Alpha-unsigned-ipa`（通常保存到 `C:\Users\Administrator\Downloads\DoudizhuCounter-Alpha-unsigned-ipa.zip`）。
2. 在工作区目录执行本地校验脚本（支持直接传入下载的 `.zip` 或解压后的 `.ipa`）：

```powershell
D:\doudizhu-counter\.venv\Scripts\python.exe tools\verify_ios_ipa.py "$env:USERPROFILE\Downloads\DoudizhuCounter-Alpha-unsigned-ipa.zip"
```

校验脚本将逐项检查：
- ZIP 归档 CRC 完整性及 `Payload/DoudizhuCounter.app/` 目录结构；
- `DoudizhuCounter` 为合法 `arm64` Mach-O 可执行文件；
- `Info.plist` 包含 `CFBundleIdentifier = com.doudizhucounter.alpha`、`UIBackgroundModes = ["audio"]`（PiP 必需）、`NSPhotoLibraryUsageDescription` 及 `doudizhucounter://` URL Scheme；
- 视觉模板 `known_layout_v1.bin`（精确 `230,400` 字节，SHA-256 `6a2d568da27ce858f90e5bc6b6ce3c16a786424d9f93ae0812872c5b07953754`）与 `known_layout_v1_meta.json` 已完整打包；
- 不含付费账号才支持的 `.appex`（`ShareExtension`）或 `com.apple.security.application-groups` Entitlement，确保免费个人 Apple ID 可直接签名安装。

---

## 2. 免费 Apple ID 签名与 App Group / Share Extension 兼容性说明

- **Alpha v0.1 真机装机目标策略（已兼容免费 Apple ID）**：
  - [project.yml](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/ios/DoudizhuCounter/project.yml) 仅构建单个主应用 Target（`com.doudizhucounter.alpha`），**不打包** [DoudizhuCounter.entitlements](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/ios/DoudizhuCounter/Resources/DoudizhuCounter.entitlements) 与 [ShareViewController.swift](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/ios/DoudizhuCounter/ShareExtension/ShareViewController.swift)，避免免费 Apple ID 因缺乏付费 App Group Entitlement（`group.com.doudizhucounter.shared`）和 Extension 独立 Profile 导致 Sideloadly / AltStore 签名报错。
  - Alpha v0.1 使用主应用本地沙盒 `Documents/ScreenshotInbox` + 系统相册 `PhotosPicker` + `ImportScreenshotIntent`（iOS 快捷指令 / 轻点背面直接传入截图并打开主 App）完成截图导入闭环，**不缩减**核心识牌、五口径记牌、规则判定与画中画能力。
  - 上述 `ShareExtension` 与 `App Group` 源码仍保留在仓库中，后续接入 Apple Developer 付费开发者账号（\$99/年）或分发阶段时可直接启用扩展。

---

## 3. 本机 Windows 10 安装环境检查（已实测部署完成）

以下组件均已通过官方安装包在本机 Windows 10 (`10.0.19045.0 AMD64`) 部署并核验存在（未安装任何 Microsoft Store 冲突版本，未登录或触碰任何 Apple ID）：

| 组件 | 实测状态与版本 | 本地路径 | 备注 |
| --- | --- | --- | --- |
| **Sideloadly (Win64)** | 已安装 | `C:\Users\Administrator\AppData\Local\Sideloadly\sideloadly.exe` | 安装器来源：`https://sideloadly.io/SideloadlySetup64.exe` |
| **iTunes (Win64 非商店版)** | 已安装 (`12.13.12.3`) | `C:\Program Files\iTunes\iTunes.exe` | Apple 官方签名安装包 |
| **Apple Mobile Device Support** | 已安装 (`20.0.1.47`) | `C:\Program Files\Common Files\Apple\Mobile Device Support\AppleMobileDeviceService.exe` | `Apple Mobile Device Service` 已运行 (`Running / Automatic`) |
| **Bonjour** | 已安装 (`3.0.0.10`) | `Bonjour Service` 已运行 (`Running / Automatic`) | 由 iCloud/Apple 组件部署 |
| **Apple 应用程序支持 (64/32 位)** | 已安装 (`8.7`) | `CoreADI64.dll` / `CoreADI.dll` (`4.17.0`) | Sideloadly 签名运行库 |
| **iCloud (Windows 非商店版)** | 已安装 (`7.21.0.23`) | `C:\Program Files (x86)\Common Files\Apple\Internet Services\iCloud.exe` | MSI 退出码 `3010`（已安装，未自动重启；如 Sideloadly 提示需重启，手动重启一次电脑即可） |

- **本机 USB 设备检查**：系统 PnP 历史记录可见 `Apple iPhone`（`VID_05AC&PID_12A8`），当前状态 `Unknown`（尚未连线或需连线后点击手机上的「信任」）。
- **安装包缓存目录**（位于工作区外 `runtime/`）：`D:\doudizhu-counter-ascii-baseline-20261105\runtime\ios-install-tools\`。

---

## 4. iPhone 15 签名安装分步指南（由您本人操作 Apple ID 与手机端）

### 第 1 步：解压缩得到 `.ipa`
右键将下载的 `DoudizhuCounter-Alpha-unsigned-ipa.zip` 解压，得到 `DoudizhuCounter-Alpha-unsigned.ipa`。

### 第 2 步：连接 iPhone 15 并建立电脑信任
1. 用 USB 数据线将 **iPhone 15** 连接到本机 Windows 10 电脑并解锁屏幕。
2. iPhone 弹窗提示「要信任此电脑吗？」时点击 **信任** 并输入锁屏密码。
3. 建议打开桌面端 **iTunes** 确认左侧/顶部出现 iPhone 设备图标（确保 `Apple Mobile Device Service` 与 USB 驱动通信正常；如提示 iCloud 需要登录，Sideloadly 通常只需安装好非商店版 iCloud 组件即可，或按 Sideloadly 提示操作）。

### 第 3 步：使用 Sideloadly 签名安装（7 天免费签）
1. 打开 **Sideloadly**。
2. 确认 **iDevice** 下拉框已识别您的 iPhone 15；将 `DoudizhuCounter-Alpha-unsigned.ipa` 拖入右侧 **IPA** 图标框。
3. 在 **Apple ID** 栏输入您的免费个人 Apple ID（或专门用于签名的备用个人 Apple ID）。
4. 点击 **Start**；首次签名时，Sideloadly 会弹窗请您输入 Apple ID 密码及苹果发送到您手机的 6 位双重认证验证码（全程在您本人界面完成，不经过本项目脚本）。
5. 等待底部状态栏显示 **`Done`**，此时 iPhone 15 主屏幕会出现「斗地主记牌器」图标。

### 第 4 步：在 iPhone 15 上开启信任与开发者模式
1. **信任开发者证书**：打开 iPhone **设置 → 通用 → VPN 与设备管理**，在「开发者 App」下找到您的 Apple ID，点击 **信任** 并确认。
2. **开启开发者模式（iOS 16+ 首次侧载必做）**：打开 iPhone **设置 → 隐私与安全性 → 开发者模式**，打开开关并按系统提示重启手机；开机后输入密码确认「打开开发者模式」。

---

## 5. 首次真机验收重点（iPhone 15 + 微信微乐斗地主）

详细验收表见 [docs/IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/docs/IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md)，首测请重点验证以下 4 项并截图反馈：

1. **离线相册截图识牌 + 人工复核扣牌**：
   - 准备几张您实际在 iPhone 15 上游玩的微乐斗地主横屏截图（包含开局 17/20 张手牌、大小王重叠手牌、桌面出牌状态、结算画面）。
   - 打开「斗地主记牌器」→ 点击 **导入截图** → 观察自动识别出的己方手牌点数、桌面点数，测试「同步识别手牌到己方持牌」与「确认扣牌并刷新画中画」。
   - **重要**：请顺便把这些 iPhone 15 原生分辨率新局截图传给我作为**独立留出测试集**（补齐记录 `#321` 缺口，用于后续优化实机识牌准确率）。
2. **画中画（PiP）启动与比例实测**：
   - 在 App 内点击 **开启画中画**，切回桌面或进入微信小程序「微乐斗地主」。
   - 依次在 App **设置** 页切换并实测 3 种画中画预设在 iPhone 15 iOS 上的实际显示与系统缩放裁剪表现：
     - `7:1`（目标细长条 `1400×200`）
     - `4:1`（备选宽条 `1200×300`）
     - `16:9`（系统标准兼容 `1280×720`）
   - 记录 App 设置页显示的「系统实测渲染尺寸」、悬浮窗在微信斗地主横屏上是否会被拉成标准比例或裁剪文字、后台切回后状态是否保持、是否存在闪烁或卡死。
3. **手动校准与持久化**：
   - 测试点击主面板牌格 `-1`、长按 `+1`、切换口径（排除己方手牌 vs 全牌库未出），完全关闭 App 重开后检查对局进度是否自动恢复。
4. **快捷指令 / 轻点背面（可选加测）**：
   - 在 iPhone 系统「快捷指令」App 新建自动化/指令：`截屏` → `导入斗地主截图到记牌器`（传入截屏结果），配合 **设置 → 辅助功能 → 触控 → 轻点背面** 测试一键截屏入牌体验。
