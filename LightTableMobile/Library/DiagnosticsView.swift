import ComposableArchitecture
import DesignKit
import Metal
import SwiftUI
import UIKit

/// Plain text, so the Copy button and the screen show exactly the same thing.
struct DiagnosticsReport: Equatable, Sendable {
    var deviceModel: String
    var systemVersion: String
    var physicalMemory: UInt64
    var availableMemory: Int
    var maxBufferLength: Int?
    var maxThreadgroupMemoryLength: Int?
    var lastRender: RenderStats?
    var events: [String] = []
    var previousRun: [String] = []

    var text: String {
        let render = lastRender.map { String(format: "%.2f s on %@", $0.seconds, $0.usedCPU ? "CPU (Metal fallback)" : "Metal") } ?? "none yet"
        let lines = [
            "Device: \(deviceModel)",
            "iOS: \(systemVersion)",
            "Physical RAM: \(Self.mb(Int(physicalMemory))) MB",
            "Available memory: \(availableMemory > 0 ? "\(Self.mb(availableMemory)) MB" : "unknown")",
            "Metal maxBufferLength: \(maxBufferLength.map { "\(Self.mb($0)) MB" } ?? "no Metal device")",
            "Metal maxThreadgroupMemoryLength: \(maxThreadgroupMemoryLength.map { "\($0) bytes" } ?? "no Metal device")",
            "Last engine render: \(render)",
        ]
        return (lines + (events.isEmpty ? [] : ["", "Recent events:"] + events)
                + (previousRun.isEmpty ? [] : ["", "Previous run:"] + previousRun)).joined(separator: "\n")
    }

    private static func mb(_ bytes: Int) -> Int { bytes / 1_048_576 }

    static func current(engine: EngineClient, events: [String] = [], previousRun: [String] = []) -> DiagnosticsReport {
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let device = MTLCreateSystemDefaultDevice()
        return DiagnosticsReport(
            deviceModel: model, systemVersion: UIDevice.current.systemVersion,
            physicalMemory: ProcessInfo.processInfo.physicalMemory, availableMemory: engine.availableMemory(),
            maxBufferLength: device?.maxBufferLength, maxThreadgroupMemoryLength: device?.maxThreadgroupMemoryLength,
            lastRender: engine.lastRender(), events: events, previousRun: previousRun)
    }
}

/// Opened by a long press on the library title; read this on a real iPhone for the first memory check.
struct DiagnosticsView: View {
    @Dependency(\.engine) private var engine
    @Dependency(\.diagnosticsLog) private var log
    @State private var report = DiagnosticsReport.current(engine: .testValue)
    @AppStorage(Appearance.accentKey, store: BackdropSettings.current.defaults) private var accent = AccentChoice.rgb.rawValue
    @AppStorage(Appearance.glitchKey, store: BackdropSettings.current.defaults) private var glitch = true
    @AppStorage(Appearance.greyKey, store: BackdropSettings.current.defaults) private var grey = 0

    private var appearance: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text("APPEARANCE").font(Theme.Typeface.eyebrow).tracking(1.2).foregroundStyle(Theme.Ink.tertiary)
            Picker("Accent", selection: $accent) {
                ForEach(AccentChoice.allCases) { Text($0.name).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("Glitch", isOn: $glitch)
            Picker("Glass", selection: $grey) {
                Text("Dark").tag(0)
                Text("Mid").tag(1)
                Text("Light").tag(2)
            }
            .pickerStyle(.segmented)
        }
        .font(Theme.Typeface.label)
        .foregroundStyle(Theme.Ink.primary)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                appearance
                ScrollView {
                    Text(report.text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(Theme.Ink.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("Refresh", systemImage: "arrow.clockwise") { report = .current(engine: engine, events: log.entries(), previousRun: DiagnosticsLog.previousRun()) }
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = report.text }
            }
            .padding(Theme.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { AppBackdrop().ignoresSafeArea() }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { report = .current(engine: engine, events: log.entries(), previousRun: DiagnosticsLog.previousRun()) }
    }
}
