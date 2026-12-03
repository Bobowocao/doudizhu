# iPhone 15 Alpha v0.1 零 Mac 构建、签名与真机安装指南

> **当前验证状态（2026-11-30）**：
> - `源码已编写`：纯 Swift 视觉识牌引擎（`KnownLayoutCardRecognizer` + `known_layout_v1.bin`）、规则与五口径状态引擎、本地持久化、快捷指令导入与可挂载在视图树中的 PiP 控制器均已编写完成。
> - `尚未执行`：因本机为 Windows 10 无 macOS/Xcode，**编译、`swift test`、模拟器构建、真机签名与安装均尚未执行**；绝不把未编译源码当成已构建版本。

---

## 一、Windows 10 零 Mac 安装到 iPhone 15 的三步操作流程

### 第 1 步：用私有 GitHub 仓库触发 macOS 云端构建（免费 0 元）
1. 在 GitHub 上新建一个**私有仓库**（Private Repository，切勿设为 Public 以免泄露您的游戏截图）。
2. 在本机工程根目录 `D:\doudizhu-counter-ascii-baseline-20261105\project` 执行推送（仅需您授权后执行）：
   ```powershell
   git init
   git add .
   git commit -m "DoudizhuCounter Alpha v0.1"
   git branch -M main
   git remote add origin https://github.com/<你的用户名>/<私有仓库名>.git
   git push -u origin main
   ```
3. 推送后 GitHub Actions 会自动在 **`macos-15`（免费私有仓每月 200 分钟额度）** 上执行工作流 `.github/workflows/ios-build-and-test.yml`：
   - 运行 `swift test`（同时校验规则、五口径状态与 10 张真实图视觉一致性）；
   - 运行 `xcodegen generate` 生成 Xcode 工程并编译 iPhone 15 模拟器；
   - 打包并上传产物 **`DoudizhuCounter-Alpha-unsigned.ipa`**。

### 第 2 步：下载 `.ipa` 并用 Sideloadly 免费签名装入 iPhone 15
1. 在 GitHub Actions 页面下载 Artifacts 中的 `DoudizhuCounter-Alpha-unsigned-ipa.zip` 并解压出 `DoudizhuCounter-Alpha-unsigned.ipa`。
2. 在 Windows 10 上安装官方 **Sideloadly**（或 AltStore）及苹果官方 **iTunes**（非 Microsoft Store 版，供 USB 识别 iPhone）。
3. 用数据线连接您的 **iPhone 15** 并点击「信任此电脑」。
4. 打开 Sideloadly：
   - **iDevice**：选择您的 iPhone 15；
   - **Apple ID**：填写您的个人 Apple ID（免费账号即可，7 天续签一次；付费 \$99/年开发者账号 1 年免重签）；
   - **IPA**：拖入 `DoudizhuCounter-Alpha-unsigned.ipa`，点击 **Start** 完成本地签名并自动安装到 iPhone 15。
5. 首次打开前，在 iPhone 15 上进入 **设置 -> 通用 -> VPN与设备管理** -> 信任您的 Apple ID 开发者证书。

### 第 3 步：配置「轻点背面两下」一键传图并在微信斗地主实测
1. 在 iPhone 15 打开系统自带 **快捷指令** App -> 新建快捷指令：
   - 动作 1：`截屏`
   - 动作 2：`导入斗地主截图到记牌器`（对应工程内 `ImportScreenshotIntent`，接收上一步的截屏）
2. 进入 **设置 -> 辅助功能 -> 触控 -> 轻点背面 -> 轻点两下**，绑定上述快捷指令。
3. 打开《斗地主记牌器》Alpha，点击 **开启画中画**，切回微信经典三人斗地主小程序进行真机测试并按 [IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md](../../docs/IOS_PIP_REAL_DEVICE_ACCEPTANCE_CHECKLIST.md) 记录反馈。

---

## 二、如果您有 macOS 电脑时的本地命令（备选）

```bash
cd ios/DoudizhuCounter
swift test -v
brew install xcodegen
xcodegen generate
open DoudizhuCounter.xcodeproj
```
然后在 Xcode `Signing & Capabilities` 选择您的 Apple Team 并 Run 到 iPhone 15 即可。
