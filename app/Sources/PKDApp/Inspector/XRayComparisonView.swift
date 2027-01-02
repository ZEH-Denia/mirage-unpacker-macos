import AppKit
import SwiftUI
import UniformTypeIdentifiers
import PKDKit

struct XRayComparisonView: View {
    let normalURL: URL
    let xrayURL: URL
    var resolveOriginal: (@MainActor (URL) async throws -> URL)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var pair: XRayFramePair?
    @State private var comparison = XRayComposition()
    @State private var frozen = false
    @State private var loadingError: String?
    @State private var saving = false
    @State private var notice: String?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("X-Ray 对比").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(saving)
            }
            Picker("显示方式", selection: $comparison.mode) {
                ForEach(XRayDisplayMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
            }
            .labelsHidden().pickerStyle(.segmented)

            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.quaternary)
                if let pair {
                    GeometryReader { proxy in
                        let canvas = pair.canvas(comparison.mode)
                        let fit = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
                        let size = CGSize(width: canvas.width * fit, height: canvas.height * fit)
                        imageArea(pair, size: size)
                            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                    }
                    .padding(8)
                } else if let loadingError {
                    ContentUnavailableView("无法对比图片", systemImage: "photo", description: Text(loadingError))
                } else {
                    ProgressView("正在读取图片…")
                }
            }
            .frame(minHeight: 176)
            controls.frame(height: 30)
            if let pair {
                HStack {
                    Text("正常图 \(Int(pair.normalSize.width)) × \(Int(pair.normalSize.height))")
                    Text("X-Ray \(Int(pair.xraySize.width)) × \(Int(pair.xraySize.height))")
                    Spacer()
                    Text("合成使用静态首帧，保留透明度")
                }
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Divider()
            HStack(spacing: 10) {
                Button("保存正常图…") { chooseDestination(for: normalURL) }
                Button("保存 X-Ray 层…") { chooseDestination(for: xrayURL) }
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("保存当前合成…") { chooseDestination(for: nil) }
                    .buttonStyle(.borderedProminent)
                    .disabled(pair == nil)
            }
            .disabled(saving)
        }
        .padding(20)
        .frame(minWidth: 600, idealWidth: 780, minHeight: 430, idealHeight: 530)
        .interactiveDismissDisabled(saving)
        .alert("保存图片", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(notice ?? "") }
        .task(id: [normalURL, xrayURL]) {
            pair = nil
            loadingError = nil
            let normal = normalURL, xray = xrayURL
            do {
                let frames = try await Task.detached(priority: .userInitiated) {
                    try XRayFramePair(normalURL: normal, xrayURL: xray, preview: true)
                }.value
                if !Task.isCancelled { pair = frames }
            } catch {
                if !Task.isCancelled { loadingError = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        switch comparison.mode {
        case .split:
            amount("对比位置", value: $comparison.split)
        case .spotlight:
            HStack {
                amount("半径", value: $comparison.radius, limits: 0.05...0.65)
                Button(frozen ? "继续跟随" : "固定位置") { frozen.toggle() }
                Text("点图可固定或解锁").foregroundStyle(.secondary).font(.caption)
            }
        case .overlay:
            amount("X-Ray 不透明度", value: $comparison.opacity)
        case .normal, .xray:
            Text((comparison.mode == .normal ? normalURL : xrayURL).lastPathComponent)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }

    private func amount(_ label: String, value: Binding<CGFloat>,
                        limits: ClosedRange<CGFloat> = 0...1) -> some View {
        HStack {
            Text(label)
            Slider(value: value, in: limits, step: 0.01) { Text(label) }
            Text("\(Int((value.wrappedValue * 100).rounded()))%")
                .monospacedDigit().frame(width: 47, alignment: .trailing)
        }
    }

    private func imageArea(_ pair: XRayFramePair, size: CGSize) -> some View {
        let lens = comparison.spotlight(in: size)
        return ZStack(alignment: .topLeading) {
            Canvas { context, area in
                context.fill(Path(CGRect(origin: .zero, size: area)), with: .color(.white.opacity(0.35)))
                var squares = Path()
                for row in 0...Int(area.height / 12) {
                    for col in stride(from: row % 2, through: Int(area.width / 12), by: 2) {
                        squares.addRect(CGRect(x: col * 12, y: row * 12, width: 12, height: 12))
                    }
                }
                context.fill(squares, with: .color(.black.opacity(0.13)))
            }
            if comparison.mode != .xray {
                Image(decorative: pair.normal, scale: 1).resizable().interpolation(.high)
            }
            if comparison.mode != .normal {
                Image(decorative: pair.xray, scale: 1).resizable().interpolation(.high)
                    .aspectRatio(pair.xraySize.width / pair.xraySize.height, contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .opacity(comparison.mode == .overlay ? Double(comparison.opacity) : 1)
                    .mask(alignment: .topLeading) {
                        switch comparison.mode {
                        case .split: Rectangle().frame(width: size.width * comparison.split)
                        case .spotlight:
                            Circle().frame(width: lens.width, height: lens.height)
                                .offset(x: lens.minX, y: lens.minY)
                        default: Rectangle()
                        }
                    }
            }
            if comparison.mode == .split {
                Rectangle().fill(.white).frame(width: 2, height: size.height)
                    .shadow(radius: 2).offset(x: size.width * comparison.split - 1)
            } else if comparison.mode == .spotlight {
                Circle().stroke(.white, lineWidth: 2).shadow(radius: 2)
                    .frame(width: lens.width, height: lens.height).offset(x: lens.minX, y: lens.minY)
            }
        }
        .frame(width: size.width, height: size.height).clipped()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("X-Ray 预览，\(comparison.mode.rawValue)")
        .onContinuousHover { phase in
            guard comparison.mode == .spotlight, !frozen, case .active(let point) = phase else { return }
            comparison.center = normalized(point, in: size)
        }
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { value in
                let point = normalized(value.location, in: size)
                if comparison.mode == .split { comparison.split = point.x }
                if comparison.mode == .spotlight { comparison.center = point }
            }
            .onEnded { _ in
                if comparison.mode == .spotlight { frozen.toggle() }
            })
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(1, max(0, point.x / max(1, size.width))),
                y: min(1, max(0, point.y / max(1, size.height))))
    }

    private func chooseDestination(for source: URL?) {
        guard !saving else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = source?.lastPathComponent ?? "X-Ray 合成.png"
        panel.message = "请使用新文件名，已有文件将保留。"
        if let type = source.flatMap({ UTType(filenameExtension: $0.pathExtension) }) {
            panel.allowedContentTypes = [type]
        } else if source == nil { panel.allowedContentTypes = [.png] }
        let snapshot = comparison, normal = normalURL, xray = xrayURL
        saving = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { saving = false; return }
            Task {
                defer { saving = false }
                do {
                    let original: URL?
                    if let source, let resolveOriginal { original = try await resolveOriginal(source) }
                    else { original = source }
                    try await Task.detached(priority: .userInitiated) {
                        if let source = original {
                            let manager = FileManager.default
                            let temp = destination.deletingLastPathComponent()
                                .appendingPathComponent(".pkd-\(UUID().uuidString)")
                            defer { try? manager.removeItem(at: temp) }
                            try manager.copyItem(at: source, to: temp)
                            try manager.moveItem(at: temp, to: destination)
                        } else {
                            try snapshot.save(normalURL: normal, xrayURL: xray, to: destination)
                        }
                    }.value
                    notice = "已保存 \(destination.lastPathComponent)"
                } catch {
                    notice = "未保存。\(error.localizedDescription)"
                }
            }
        }
    }
}
