//
// ConfigTabView.swift
// DoudizhuCounter (v2.1.0 - Tab 2「配置」：通道切换、主题、新局震动、耳机静音锁、PiP 比例与诊断)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI

struct ConfigTabView: View {
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var voiceAdvisor: VoiceAdvisorEngine
    @Binding var showDiagnosticsSheet: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(
                        "画面采集通道",
                        selection: Binding(
                            get: { pipeline.captureChannel },
                            set: { mode in
                                pipeline.setCaptureChannel(mode)
                            }
                        )
                    ) {
                        ForEach(CaptureChannelMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Picker(
                        "默认识别平台",
                        selection: Binding(
                            get: { pipeline.platformPreset },
                            set: { preset in
                                pipeline.setPlatformPreset(preset)
                            }
                        )
                    ) {
                        ForEach(PlatformPreset.allCases) { preset in
                            Text(preset.displayName).tag(preset)
                        }
                    }

                    Toggle(
                        "新局切换震动提示",
                        isOn: Binding(
                            get: { pipeline.isNewRoundHapticEnabled },
                            set: { enabled in
                                pipeline.setNewRoundHapticEnabled(enabled)
                            }
                        )
                    )
                } header: {
                    Text("采集与识别")
                } footer: {
                    Text("ReplayKit 扩展内置 3.5 FPS 纯 Swift 模板识牌，严禁加载 CoreML；快捷指令通道支持低频无痕补兜底。")
                }

                Section {
                    Picker(
                        "界面外观主题",
                        selection: Binding(
                            get: { pipeline.appThemeMode },
                            set: { theme in
                                pipeline.setAppThemeMode(theme)
                            }
                        )
                    ) {
                        ForEach(AppThemeMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Picker(
                        "悬浮条画幅比例",
                        selection: $pip.aspectPreset
                    ) {
                        ForEach(PiPAspectPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .onChange(of: pip.aspectPreset) { _ in
                        pip.applyAspectPreset(
                            counts: pipeline.activeDisplayCounts(tracker: tracker),
                            roundSequence: pipeline.activeDisplayRoundSequence(tracker: tracker),
                            viewMode: .unknownOutsideHand,
                            hasSelfHand: pipeline.activeDisplayHasSelfHand(tracker: tracker)
                        )
                    }
                } header: {
                    Text("外观与悬浮窗")
                } footer: {
                    Text("斗地主悬浮条维持 15 列及右侧 AI 位；陕西挖坑与三代自动隐藏大小王并采用 3|2|A..4 共 13 列。")
                }

                Section {
                    Toggle(
                        "外放静音锁（仅耳机播报）",
                        isOn: Binding(
                            get: { pipeline.isSpeakerMuteLockEnabled },
                            set: { enabled in
                                pipeline.setSpeakerMuteLockEnabled(enabled)
                            }
                        )
                    )

                    LabeledContent("当前音频路由", value: voiceAdvisor.activeRouteSummary)
                    LabeledContent("防外放状态", value: voiceAdvisor.lastVoiceStatusText)
                } header: {
                    Text("语音防外放（仅斗地主生效）")
                } footer: {
                    Text("默认强制开启静音锁：未检测到蓝牙耳机/AirPods/有线耳机时彻底静默，防止公放泄密。挖坑与三代为纯记牌模式，不播报任何语音。")
                }

                Section("扩展通信与系统诊断") {
                    LabeledContent("版本信息", value: "v2.1.4 (Build 46)")
                    LabeledContent("本地回环监听", value: inputManager.loopbackServerStatus)
                    LabeledContent("App Group 状态", value: inputManager.appGroupDiagnosticText)
                    LabeledContent("当前通信通道", value: inputManager.lastBroadcastTransportLabel)
                    LabeledContent(
                        "ReplayKit 扩展状态",
                        value: inputManager.isBroadcastExtensionActive ? "推帧运行中" : "待命"
                    )
                    LabeledContent("收到扩展帧数", value: "\(inputManager.receivedBroadcastFrames)")
                    LabeledContent(
                        "最近帧分辨率",
                        value: "\(inputManager.lastBroadcastFrameResolution) (rot=\(inputManager.lastBroadcastOrientationRaw), \(inputManager.lastBroadcastPixelFormat))"
                    )
                    if let skipReason = inputManager.lastBroadcastSkipReason {
                        LabeledContent("跳帧/拦截原因", value: skipReason)
                    }
                    LabeledContent("最近识别结果", value: inputManager.lastBroadcastRecognitionSummary)
                    if let hb = inputManager.lastBroadcastHeartbeatAt {
                        LabeledContent("扩展最近心跳", value: hb.formatted(date: .omitted, time: .standard))
                    }
                    Button {
                        showDiagnosticsSheet = true
                    } label: {
                        Label("打开五口径与逐帧审计诊断", systemImage: "stethoscope")
                    }
                }
            }
            .navigationTitle("配置")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
#endif
