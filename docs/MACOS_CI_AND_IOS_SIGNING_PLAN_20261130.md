# macOS 云端构建、Swift 跨平台验证与 iPhone 真机签名安装方案（2026-11-30）

> **当前本机环境实查（Windows 10）**：
> - 已安装：`git`（`D:\Program Files\Git\bin\git.exe`）、Python 3.11.15（`D:\doudizhu-counter\.venv\Scripts\python.exe`）。
> - 未安装：`swift`、`swiftc`、`docker`、`gh`、`clang`、`cmake`；`wsl` 未安装 Linux 发行版；无 macOS 硬件与 Xcode。
> - **严格授权红线**：未经用户明确授权，绝不擅自上传私人代码到外部平台、不新建外部账号、不产生任何付费、不修改全局系统软件。

---

## 一、五种构建与验证方案对比评估

| 方案 | 可执行范围 | 成本与资源门槛 | 优点与限制 | 需用户提供的授权/条件 |
|---|---|---|---|---|
| **1. GitHub Actions `macos-15` Runner（首选免费路线）** | ① `pytest` Python 回归<br>② `swift test`（含跨语言契约 + 10 张真实图视觉一致性测试）<br>③ `xcodegen generate` 生成 `.xcodeproj`<br>④ `xcodebuild` iPhone 15 模拟器编译与测试<br>⑤ 生成未签名 `.ipa` 产物 | 私有仓库每月免费 **200 分钟** macOS（约可跑 30~40 次完整构建）；公开仓不限时（本项目含私有游戏截图，**必须使用私有仓库**） | **零硬件成本、官方 Xcode 16 / macOS 15 环境**；局限：云端产物为未签名包，需下载到本地配合 Sideloadly/AltStore 签名装机 | 1. 允许新建/授权一个**私有** GitHub 仓库并将工程推送上去<br>2. （可选）配置个人 Apple 证书 Secrets，或只导出未签名 `.ipa` 在本地签名 |
| **2. Windows 本机 Sideloadly / AltStore 真机签名安装（配合方案 1）** | 将 GitHub Actions 构建出的未签名 `.ipa` 安装到 **iPhone 15** 真机 | 个人免费 Apple ID：**0 元**（7 天续签）；Apple 开发者账号：**\$99/年**（1 年免重签） | **在 Windows 10 上无需 Mac 即可把自编 iOS App 装到真实 iPhone 15**，支持 PiP 与快捷指令真机实测 | 用户本人的 Apple ID 登录 Sideloadly（在用户设备本地完成，AI 不索要密码） |
| **3. Codemagic / Bitrise 云端 CI** | Xcode 构建 + TestFlight / 签名打包 | Codemagic 免费层每月 500 构建分钟（Mac M2），超出付费 | 对 Swift/iOS 打包开箱即用；仍需授权推送仓库及配置 App Store Connect API Key / 证书 | 账号注册授权、仓库访问授权、签名证书 |
| **4. 远程云 Mac（MacinCloud / MacStadium / AWS EC2 Mac）** | 完整交互式 Xcode GUI 调试、实时真机远程调试 | 按小时或包月付费（约 \$20~35/月，AWS Mac 按整主机 24h 起租） | 可直接打开 Xcode 调试器看图形界面；缺点是**需付费**且真机 USB 透传复杂 | 明确付费授权 |
| **5. Windows 本地 Swift 工具链 / WSL Ubuntu Swift** | **仅限**纯 Swift 核心库（`Models` / `Vision` / `Tracking`）的 `swift test` 编译与单测 | 免费（需下载安装约 1~2 GB 工具链） | 可在本地即时验证跨语言契约与纯 Swift 识牌一致；**完全无法编译 UIKit / AVKit PiP / SwiftUI iOS App，无法跑模拟器与真机** | 明确授权允许在本机安装 WSL Ubuntu 或 Swift for Windows |

---

## 二、推荐执行路径（零硬件采购、最快拿到 iPhone 15 可安装版本）

1. **已在本机落地（零外部依赖，已完成准备）**：
   - 已将 `KnownLayoutCardRecognizer`（视觉识牌核心）与 `DoudizhuRules` / `GameTrackerState` / `FrameComparisonEngine` 全部放入零第三方依赖的 `DoudizhuCounterCore` Swift Package，确保 **`swift test` 可在任何 macOS Runner 上直接验证全部算法与 10 张真实图一致性**。
   - 已在工程内编写可复现工作流 [ios-build-and-test.yml](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/.github/workflows/ios-build-and-test.yml)。
2. **待您授权即可立刻打通的云端构建与装机闭环**：
   - **Step A**：授权新建私有 GitHub 仓库并推送当前 `project/` 目录 → 触发 `macos-15` Runner 自动执行 `swift test` + `xcodegen` + `iPhone 15 Simulator` 构建，同时输出未签名 `.ipa` Artifact。
   - **Step B**：从 Actions 下载 `.ipa` 到本机 Windows 10，用 **Sideloadly**（通过 USB 连接您的 iPhone 15 并输入个人 Apple ID）完成真机签名与安装，按 [IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md](file:///d:/doudizhu-counter-ascii-baseline-20261105/project/docs/IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md) 执行真机 PiP 实测。

---

## 三、明确需要用户参与或授权的事项清单（当前未自动执行）

1. **GitHub 私有仓库授权**：是否允许使用您的 GitHub 账号创建私有仓库并推送代码以运行 `.github/workflows/ios-build-and-test.yml`？
2. **Apple ID 真机签名**：真机安装须使用您的 Apple ID（免费个人账号 7 天有效期，或付费开发者账号）在您本地设备签名。
3. **本机工具安装（可选）**：若希望先在 Windows 本机跑纯 Swift 核心单测（`swift test`），需授权安装 Swift for Windows 或 WSL Ubuntu + Swift。
