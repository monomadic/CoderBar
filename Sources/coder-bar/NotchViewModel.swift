import SwiftUI
import CoderBarKit

/// State machine for the notch island: collapsed/expanded, hover-to-expand,
/// auto-collapse on mouse leave, transient alert reveal, session cycling.
/// Mirrors the original's NotchViewModel behaviour.
@MainActor
final class NotchViewModel: ObservableObject {
    @Published var compactNotchWidth: CGFloat = 0
    @Published var expandedHeaderHeight: CGFloat = NSStatusBar.system.thickness
    @Published var compactHeight: CGFloat = 31
    @Published var compactRightWidth: CGFloat = 37
    let compactLeftWidth: CGFloat = 47

    var compactWidth: CGFloat { compactLeftWidth + compactNotchWidth + compactRightWidth }

    @Published private(set) var isPeeking = false
    var recessedHeight: CGFloat { compactHeight + (isPeeking ? 5 : 0) }

    @Published var searching = false
    @Published var searchSelection = 0
    var searchCount = 0
    @Published var isExpanded = false
    @Published var isAlertFlashing = false
    @Published var cycleIndex = 0
    @Published var dragOffset: CGSize = .zero
    @Published var completionCard: CompletionCard?

    struct CompletionCard: Equatable {
        var title: String
        var model: String?
        var durationText: String
        var costText: String
    }

    weak var controller: NotchPanelController?

    private var hoverTimer: Timer?
    var collapseTimer: Timer?
    private var alertTimer: Timer?
    private var cooldownUntil: Date = .distantPast
    private var dragStartOffset: CGSize = .zero
    private var isDragging = false

    // MARK: - Hover

    func pointerEntered(_ inside: Bool) {
        guard !isExpanded else { return }
        let peek = inside && model?.panelTriggerMode == .click
        if peek != isPeeking {
            isPeeking = peek
            controller?.position(expanded: false, animated: true)
        }
        guard inside, model?.panelTriggerMode == .hover else {
            hoverTimer?.invalidate()
            hoverTimer = nil
            return
        }
        guard hoverTimer == nil else { return }
        hoverTimer = Timer.scheduledTimer(
            withTimeInterval: max(model?.hoverDelaySeconds ?? 0.02, cooldownUntil.timeIntervalSinceNow),
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hoverTimer = nil
                if self.controller?.pointerInTriggerZone == true { self.expand() }
            }
        }
    }

    // MARK: - Expand / collapse

    func expand(transient: Bool = false) {
        guard !isExpanded else { return }
        cancelScheduledCollapse()
        hoverTimer?.invalidate()
        hoverTimer = nil
        isPeeking = false
        controller?.setExpanded(true)
        withAnimation(
            .timingCurve(0.42, 0.00, 0.58, 1.00,
                         duration: model?.expansionDurationSeconds ?? 0.10)
        ) {
            isExpanded = true
        }
        controller?.updateSearchShortcut()
        cooldownUntil = .distantPast
        if transient {
            collapseTimer?.invalidate()
            collapseTimer = Timer.scheduledTimer(
                withTimeInterval: model?.alertDwellSeconds ?? 5,
                repeats: false
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.collapseIfMouseOutside()
                }
            }
        }
    }

    func collapse() {
        guard isExpanded else { return }
        hoverTimer?.invalidate()
        hoverTimer = nil
        cancelScheduledCollapse()
        withAnimation(
            .timingCurve(0.42, 0.00, 0.58, 1.00,
                         duration: model?.collapseDurationSeconds ?? 0.10)
        ) {
            searching = false
            isExpanded = false
        }
        controller?.setExpanded(false)
        cooldownUntil = Date().addingTimeInterval(0.12)
    }

    func scheduleCollapseAfterMouseLeave() {
        if ProcessInfo.processInfo.environment["CODERBAR_DEBUG_DISABLE_AUTO_COLLAPSE"] != nil {
            return
        }
        guard model?.autoCollapseOnMouseLeave != false,
              isExpanded,
              collapseTimer == nil
        else { return }
        collapseTimer = Timer.scheduledTimer(withTimeInterval: model?.mouseLeaveDelaySeconds ?? 0.02, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.collapseTimer = nil
                self?.collapseIfMouseOutside()
            }
        }
    }

    func cancelScheduledCollapse() {
        collapseTimer?.invalidate()
        collapseTimer = nil
    }

    func collapseIfMouseOutside() {
        guard let controller else { return }
        let mouse = NSEvent.mouseLocation
        if !controller.windowFrame.contains(mouse) {
            collapse()
        }
    }

    // MARK: - Session cycling (Option+click or scroll wheel)

    var runningSessions: [SessionStore.Session] {
        model?.store?.visibleActiveSessions ?? []
    }

    weak var model: AppModel?

    init() {
        if ProcessInfo.processInfo.environment["CODERBAR_DEBUG_AUTO_EXPAND"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.expand()
            }
        }
        if ProcessInfo.processInfo.environment["CODERBAR_DEBUG_AUTO_COLLAPSE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.expand()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.collapse()
                }
            }
        }
    }

    var frontSession: SessionStore.Session? {
        let running = runningSessions.sorted { $0.startedAt > $1.startedAt }
        if running.isEmpty { return nil }
        if cycleIndex < running.count {
            return running[cycleIndex]
        }
        cycleIndex = 0
        return running.first
    }

    func cycle(_ delta: Int = 1) {
        let running = runningSessions
        guard !running.isEmpty else { return }
        cycleIndex = ((cycleIndex + delta) % running.count + running.count) % running.count
    }

    // MARK: - Alert flash

    func onAlert() {
        isAlertFlashing = true
        alertTimer?.invalidate()
        alertTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isAlertFlashing = false
            }
        }
    }

    // MARK: - Completion card (original's CompletionCardView)

    func showCompletion(_ session: SessionStore.Session) {
        let end = session.endedAt ?? Date()
        let secs = max(0, end.timeIntervalSince(session.startedAt))
        let dur = secs < 60 ? "\(Int(secs))s"
            : secs < 3600 ? "\(Int(secs / 60))m \(Int(secs.truncatingRemainder(dividingBy: 60)))s"
            : "\(Int(secs / 3600))h"
        completionCard = CompletionCard(
            title: session.displayTitle,
            model: session.model,
            durationText: dur,
            costText: session.costEstimate > 0
                ? String(format: "~$%.3f", session.costEstimate)
                : "no cost data"
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            Task { @MainActor in
                if self?.completionCard?.title == session.displayTitle {
                    self?.completionCard = nil
                }
            }
        }
    }

    // MARK: - Drag

    func dragBegan() {
        guard !isDragging else { return }
        isDragging = true
        dragStartOffset = dragOffset
    }

    func dragMoved(_ translation: CGSize) {
        let next = CGSize(width: dragStartOffset.width + translation.width,
                          height: dragStartOffset.height + translation.height)
        controller?.applyDragOffset(next)
    }

    func dragEnded() {
        isDragging = false
        controller?.persistDragOffset()
    }

    func sessionsDidChange() {
        objectWillChange.send()
    }

}
