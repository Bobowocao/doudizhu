//
// ContentView.swift
// DoudizhuCounter (v2.1.0 - 商业化三栏导航框架 + 永久常驻 PiP 宿主层 + 浅/深色自适应)
//
#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var tracker: GameTrackerState
    @ObservedObject var pipeline: AutoFramePipeline
    @ObservedObject var pip: PiPManager
    @ObservedObject var inputManager: ScreenshotInputManager
    @ObservedObject var autoCaptureTimer: AutoCaptureTimerManager
    @ObservedObject var voiceAdvisor: VoiceAdvisorEngine
    @ObservedObject var calculator: CalculatorEngine
    @ObservedObject private var monitor: BackgroundScreenshotMonitor
    @ObservedObject private var pureCounter: PureCardCounterEngine

    @State private var selectedTab: Int = 0
    @State private var showDiagnosticsSheet: Bool = false

    init(
        tracker: GameTrackerState,
        pipeline: AutoFramePipeline,
        pip: PiPManager,
        inputManager: ScreenshotInputManager,
        autoCaptureTimer: AutoCaptureTimerManager,
        voiceAdvisor: VoiceAdvisorEngine,
        calculator: CalculatorEngine
    ) {
        self.tracker = tracker
        self.pipeline = pipeline
        self.pip = pip
        self.inputManager = inputManager
        self.autoCaptureTimer = autoCaptureTimer
        self.voiceAdvisor = voiceAdvisor
        self.calculator = calculator
        self._monitor = ObservedObject(wrappedValue: inputManager.screenshotMonitor)
        self._pureCounter = ObservedObject(wrappedValue: pipeline.pureCounter)
    }

    private var resolvedColorScheme: ColorScheme? {
        switch pipeline.appThemeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            // 永久常驻非零尺寸宿主层，保证切 Tab 期间 AVSampleBufferDisplayLayer 绝不脱离窗口树导致黑屏断流
            PiPPreviewHostView(displayLayer: pip.displayLayer) {
                _ = inputManager.bindActivePiPSession(tracker: tracker, pipeline: pipeline, pip: pip)
            }
            .frame(width: 160, height: 20)
            .opacity(0.005)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            TabView(selection: $selectedTab) {
                StartTabView(
                    tracker: tracker,
                    pipeline: pipeline,
                    pureCounter: pureCounter,
                    pip: pip,
                    inputManager: inputManager,
                    autoCaptureTimer: autoCaptureTimer,
                    voiceAdvisor: voiceAdvisor,
                    monitor: monitor
                )
                .tabItem {
                    Label("开始", systemImage: "play.circle.fill")
                }
                .tag(0)

                ConfigTabView(
                    tracker: tracker,
                    pipeline: pipeline,
                    pip: pip,
                    inputManager: inputManager,
                    voiceAdvisor: voiceAdvisor,
                    showDiagnosticsSheet: $showDiagnosticsSheet
                )
                .tabItem {
                    Label("配置", systemImage: "slider.horizontal.3")
                }
                .tag(1)

                ToolsTabView(
                    tracker: tracker,
                    pipeline: pipeline,
                    pureCounter: pureCounter,
                    pip: pip,
                    inputManager: inputManager,
                    calculator: calculator
                )
                .tabItem {
                    Label("工具", systemImage: "wrench.and.screwdriver.fill")
                }
                .tag(2)
            }
        }
        .preferredColorScheme(resolvedColorScheme)
        .sheet(isPresented: $showDiagnosticsSheet) {
            NavigationStack {
                SettingsView(tracker: tracker, pipeline: pipeline, pip: pip)
                    .navigationTitle("五口径与逐帧审计")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("完成") {
                                showDiagnosticsSheet = false
                            }
                        }
                    }
            }
        }
    }
}
#endif
