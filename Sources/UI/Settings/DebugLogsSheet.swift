import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Timestamped `.txt` file payload exported through `ShareLink` when the user shares the
/// currently selected debug log scope/filter.
private struct LogSharePayload: Transferable, Sendable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { payload in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let stamp = formatter.string(from: Date())
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("CineGlass-logs-\(stamp).txt")
            try Data(payload.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

/// In-app Debug Logs viewer opened from Settings (Stage 9B-Fix-2C).
///
/// * **Scope picker:** Current (`session-current.log`) | Previous (`session-previous.log`) |
///   System (OSLog) — unified entries for Apple framework / AVFoundation / CoreML / Metal notices.
/// * **Filter chips:** All · Capture · Depth · Camera · Export · Errors.
/// * **Monospaced selectable log view** that auto-scrolls to the newest line.
/// * **Sticky action bar:** Copy All (with "Copied N lines" feedback), Share `.txt`
///   (`CineGlass-logs-YYYYMMDD-HHmmss.txt`), and Clear (with destructive confirmation).
struct DebugLogsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope: LogScope = .current
    @State private var filter: LogFilter = .all
    @State private var rawText = ""
    @State private var displayedText = ""
    @State private var exportText = ""
    @State private var copyFeedback: String?
    @State private var showsClearConfirmation = false
    @State private var incompleteBreadcrumb: String?
    @State private var feedbackTask: Task<Void, Never>?

    private static let bottomAnchorID = "debug-logs-bottom-anchor"
    private static let maxDisplayedLines = 1500

    var body: some View {
        ZStack {
            ThemeTokens.chassis.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                header
                if let incompleteBreadcrumb {
                    DarkroomBannerView(
                        kind: .error,
                        message: "Previous session stopped during \(incompleteBreadcrumb)."
                    ) {
                        ActionBreadcrumb.clear()
                        self.incompleteBreadcrumb = nil
                    }
                    .accessibilityLabel("Previous session stopped during \(incompleteBreadcrumb)")
                }
                scopePicker
                filterChips
                logViewer
            }
            .padding(.horizontal, ThemeTokens.Spacing.lg)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                actionBar
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .task {
            incompleteBreadcrumb = ActionBreadcrumb.incomplete()
            reload()
        }
        .onChange(of: scope) { _, _ in
            copyFeedback = nil
            reload()
        }
        .onChange(of: filter) { _, _ in
            copyFeedback = nil
            updateDisplayedText()
        }
        .confirmationDialog(
            "Clear stored logs?",
            isPresented: $showsClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Logs", role: .destructive) {
                AppSessionLogger.shared.clearStoredLogs()
                rawText = ""
                displayedText = ""
                exportText = AppSessionLogger.shared.exportBundleText(scope: scope, filter: filter)
                showFeedback("Cleared stored logs")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes session-current.log and session-previous.log from Application Support/CineGlassLogs. System (OSLog) entries stay under iOS control.")
        }
        .onDisappear {
            feedbackTask?.cancel()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("DIAGNOSTICS")
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                Text("Debug Logs")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            RamsIconButton(
                label: "Close debug logs",
                action: { dismiss() }
            ) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
            }
        }
    }

    // MARK: - Scope picker

    private var scopePicker: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            ForEach(LogScope.allCases) { option in
                scopeButton(option)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Log scope")
    }

    private func scopeButton(_ option: LogScope) -> some View {
        let isSelected = option == scope
        return Button {
            guard !isSelected else { return }
            scope = option
        } label: {
            Text(option.rawValue)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(isSelected ? ThemeTokens.chassis : ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    isSelected ? ThemeTokens.signalAmber : ThemeTokens.tactileKey,
                    in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(option.rawValue) logs")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Filter chips

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LogFilter.allCases) { option in
                    filterChip(option)
                }
            }
            .padding(.vertical, 2)
        }
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Log filter")
    }

    private func filterChip(_ option: LogFilter) -> some View {
        let isSelected = option == filter
        return Button {
            filter = option
        } label: {
            Text(option.rawValue)
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                .foregroundStyle(isSelected ? ThemeTokens.chassis : ThemeTokens.boneWhite)
                .padding(.horizontal, 14)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(
                    Capsule().fill(isSelected ? ThemeTokens.signalAmber : ThemeTokens.tactileKey)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(option.rawValue) log filter")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Log viewer

    private var logViewer: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if showsEmptyState {
                        emptyState
                    } else {
                        Text(displayedText)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(ThemeTokens.boneWhite)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("Debug log output")
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorID)
                }
                .padding(12)
            }
            .scrollIndicators(.visible)
            .background(
                ThemeTokens.recessedWell,
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .onAppear {
                scrollToBottom(proxy, animated: false)
            }
            .onChange(of: displayedText) { _, _ in
                scrollToBottom(proxy, animated: !reduceMotion)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        Text(emptyStateMessage)
            .font(ThemeTokens.monoDigits(.footnote, weight: .medium))
            .foregroundStyle(ThemeTokens.graphite)
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .center)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
    }

    private var emptyStateMessage: String {
        if filter != .all {
            return "No \(filter.rawValue) log lines in \(scope.rawValue)."
        }
        return "No log entries recorded yet for \(scope.rawValue)."
    }

    private var showsEmptyState: Bool {
        if displayedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if filter != .all {
            let hasLogLine = displayedText
                .split(separator: "\n")
                .contains { line in
                    line.hasPrefix("[") && (line.contains("] [RAM:") || line.contains("] [OSLOG]"))
                }
            return !hasLogLine
        }
        return false
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        } else {
            proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
        }
    }

    // MARK: - Sticky action bar

    private var actionBar: some View {
        VStack(spacing: 8) {
            if let copyFeedback {
                Text(copyFeedback)
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule().fill(ThemeTokens.tactileKey)
                    )
                    .transition(.opacity)
                    .accessibilityLabel(copyFeedback)
            }
            HStack(spacing: 8) {
                copyButton
                shareButton
                clearButton
            }
        }
        .padding(.horizontal, ThemeTokens.Spacing.lg)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .background {
            ThemeTokens.chassis
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(ThemeTokens.tactileHairline)
                        .frame(height: 1)
                }
                .ignoresSafeArea(edges: .bottom)
        }
    }

    private var copyButton: some View {
        Button {
            copyAll()
        } label: {
            actionLabel(title: "Copy All", systemImage: "doc.on.doc", tint: ThemeTokens.signalAmber)
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Copy all debug logs")
        .accessibilityHint("Copies the selected scope with the active filter to the clipboard.")
    }

    private var shareButton: some View {
        ShareLink(
            item: LogSharePayload(text: exportText),
            preview: SharePreview("CineGlass Debug Logs", image: Image(systemName: "doc.text"))
        ) {
            actionLabel(title: "Share .txt", systemImage: "square.and.arrow.up", tint: ThemeTokens.boneWhite)
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Share debug logs as text file")
        .accessibilityHint("Exports a timestamped CineGlass logs text file.")
    }

    private var clearButton: some View {
        Button {
            showsClearConfirmation = true
        } label: {
            actionLabel(title: "Clear", systemImage: "trash", tint: ThemeTokens.instrumentRed)
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Clear stored session logs")
    }

    private func actionLabel(title: String, systemImage: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
        .background(ThemeTokens.tactileKey, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
    }

    // MARK: - Data & actions

    private func reload() {
        rawText = AppSessionLogger.shared.logText(scope: scope)
        updateDisplayedText()
    }

    private func updateDisplayedText() {
        let filtered = AppSessionLogger.filteredLogText(rawText, filter: filter)
        let lines = filtered.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count > Self.maxDisplayedLines {
            let tail = lines.suffix(Self.maxDisplayedLines).joined(separator: "\n")
            displayedText = "… Showing last \(Self.maxDisplayedLines) of \(lines.count) lines · Copy All / Share includes the full log.\n" + tail
        } else {
            displayedText = filtered
        }
        // Cache the export bundle (and OSLog read) so body re-evaluations driven by feedback
        // state never rescan OSLogStore synchronously; only scope/filter/data changes refresh it.
        exportText = AppSessionLogger.shared.exportBundleText(scope: scope, filter: filter)
    }

    private func copyAll() {
        let bundle = exportText
        let logPortion = bundle
            .components(separatedBy: "\n\n")
            .dropFirst()
            .joined(separator: "\n\n")
        let lineCount = logPortion
            .split(separator: "\n", omittingEmptySubsequences: true)
            .count
        UIPasteboard.general.string = bundle
        showFeedback("Copied \(lineCount) lines")
    }

    private func showFeedback(_ message: String) {
        feedbackTask?.cancel()
        copyFeedback = message
        UIAccessibility.post(notification: .announcement, argument: message)
        feedbackTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            copyFeedback = nil
        }
    }
}
