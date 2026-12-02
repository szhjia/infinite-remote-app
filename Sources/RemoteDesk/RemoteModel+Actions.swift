import Foundation
import Observation
import RemoteCore

extension RemoteModel {
    @MainActor @Observable
    final class ExecutionState {
        fileprivate var isRunning = false
        fileprivate var pendingAction: Task<Void, Never>?
        fileprivate var navigationTask: Task<Void, Never>?
        fileprivate var navigationQueue: [(AgentAction, ForegroundContext)] = []
    }

    var isRunning: Bool {
        execution.isRunning
    }

    var canDispatchAction: Bool {
        !execution.isRunning || execution.navigationTask != nil
    }

    func cancelPendingAction() {
        guard let action = execution.pendingAction else { return }
        action.cancel()
        execution.pendingAction = nil
        execution.isRunning = false
    }

    func cancelNavigation() {
        if let task = execution.navigationTask {
            task.cancel()
            execution.navigationTask = nil
            execution.navigationQueue.removeAll()
            execution.isRunning = false
        }
    }

    private func enqueueNavigation(_ action: AgentAction, in context: ForegroundContext) {
        execution.navigationQueue.append((action, context))
        guard execution.navigationTask == nil else { return }
        execution.isRunning = true
        execution.navigationTask = Task {
            defer {
                if !Task.isCancelled {
                    execution.navigationTask = nil
                    execution.isRunning = false
                }
            }
            while !Task.isCancelled, !execution.navigationQueue.isEmpty {
                let (next, destination) = execution.navigationQueue.removeFirst()
                guard destination.sameRoute(as: foreground()) else { continue }
                do {
                    switch next {
                    case let .videoNavigation(command):
                        try await runVideo(command, destination) { Task.isCancelled ? nil : self.foreground() }
                    default:
                        try await runAction(next, AppTarget(bundleID: destination.bundleID))
                    }
                    guard !Task.isCancelled else { return }
                    messages.feedback = L10n.format("已执行：%@", String(describing: next.title))
                } catch {
                    guard !Task.isCancelled else { return }
                    self.messages.error = error.localizedDescription
                    // Do not confirm a selection after the preceding move failed.
                    execution.navigationQueue.removeAll { destination.sameRoute(as: $0.1) }
                }
            }
        }
    }

    func perform(_ action: AgentAction, context: ForegroundContext?) {
        guard canDispatchAction else { return }
        guard permits(action) else {
            requestedPermission = .accessibility
            return
        }
        if case .foregroundKey = action, context == nil {
            return
        }
        messages.error = nil
        if let context, routeNavigation(action, in: context) {
            return
        }
        if execution.navigationTask != nil {
            cancelGestures()
        }
        if case let .qqMusic(command) = action {
            performMusicNavigation(command, context: context)
            return
        }
        if action == .mediaChooser || action == .appSwitcher {
            cancelGestures()
            if action == .mediaChooser {
                onShowMedia?()
            } else {
                onSwitchApps?()
            }
            return
        }
        run(action, context: context)
    }

    private func permits(_ action: AgentAction) -> Bool {
        switch action {
        case .shortcut, .foregroundKey, .systemShortcut, .mediaPlayPause: canPost
        case .appleMenu, .dictation, .finder, .qqMusic, .videoNavigation: canUseAccessibility
        default: true
        }
    }

    private func routeNavigation(_ action: AgentAction, in context: ForegroundContext) -> Bool {
        switch action {
        case .videoNavigation:
            if canPost {
                enqueueNavigation(action, in: context)
            } else {
                requestedPermission = .accessibility
            }
        case .foregroundKey:
            enqueueNavigation(action, in: context)
        default:
            return false
        }
        return true
    }

    private func performMusicNavigation(_ command: QQMusicCommand, context: ForegroundContext?) {
        guard canPost, let context, sameFocus(context) else { return }
        let previousArea = qqMusic.area(in: context)
        do {
            try qqMusic.run(command, in: context)
            if previousArea != qqMusic.area(in: context) {
                for tap in pendingTaps.values {
                    tap.task.cancel()
                }
                pendingTaps.removeAll()
                let repeatingKey = command == .up ? "up" : command == .down ? "down" : nil
                for key in Array(gestures.keys) where key != repeatingKey {
                    if let press = gestures.removeValue(forKey: key) {
                        endGesture(press)
                    }
                }
            }
            messages.feedback = qqMusic.area(in: context).map { area in
                L10n.tr(area == .sidebar ? "QQ 音乐 · 歌单" : "QQ 音乐 · 曲目")
            }
        } catch {
            messages.error = error.localizedDescription
        }
    }

    private func run(_ action: AgentAction, context: ForegroundContext?) {
        execution.isRunning = true
        messages.feedback = nil
        let target = context.map { current in
            apps.first { $0.bundleID == current.bundleID } ?? AppTarget(bundleID: current.bundleID)
        }
        let generation = contextGeneration
        execution.pendingAction = Task {
            guard !Task.isCancelled else { return }
            // Once execution starts, keep the busy state until the runner returns.
            execution.pendingAction = nil
            defer { execution.isRunning = false }
            if let context, generation != contextGeneration || !context.sameRoute(as: foreground()) {
                return
            }
            do {
                try await runAction(action, target)
                messages.feedback = L10n.format("已执行：%@", String(describing: action.title))
            } catch {
                self.messages.error = error.localizedDescription
            }
        }
    }
}
