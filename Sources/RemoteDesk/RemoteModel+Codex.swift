import Foundation
import RemoteCore

extension RemoteModel {
    static let codexPhysicalKeys = [0x3E: "voice", 0x28: "ok", 0xF1: "back", 0x52: "up", 0x51: "down"]
    static let codexCaptureUnavailable = "无法接管遥控器按键，macOS 仍可能收到原生按键。"
    private static let codexTargetUnavailable = "无法确认当前 Codex 对话或按键目标。"

    struct CodexVoicePress {
        let input: InputCode
        let origin: RemoteInputOrigin
        let context: ForegroundContext
    }

    func cancelCodexDraft() {
        codexDraftTask?.cancel()
        codexDraftTask = nil
        codexVoice = nil
        codexDraft.cancel()
    }

    func cancelCodexScroll() {
        codexScroll?.task.cancel()
        codexScroll = nil
    }

    func codexCaptureIsCurrent(_ voice: CodexVoicePress) -> Bool {
        let enter = InputCode(
            collectionPage: 1,
            collectionUsage: 6,
            page: 7,
            usage: 0x28,
            report: voice.input.report,
            value: 1
        )
        return isEnabled && canReadKeys && canUseAccessibility && canPost && !isDiagnosing && learning == nil
            && calibrationConflict == nil && usesCodexPreset(in: voice.context) && voice.context.matches(foreground())
            && hid.preservesNativeF5 && !hid.captures(voice.input, from: voice.origin)
            && hid.captures(enter, from: voice.origin)
    }

    func handleCodexKey(
        _ key: String,
        input: InputCode,
        origin: RemoteInputOrigin?,
        captured: Bool,
        context: ForegroundContext
    ) {
        guard Self.codexPhysicalKeys[input.keyboardUsage ?? -1] == key, let origin else {
            cancelCodexDraft()
            cancelCodexScroll()
            messages.feedback = L10n.tr(Self.codexTargetUnavailable)
            return
        }
        if key == "voice" {
            beginCodexVoice(CodexVoicePress(input: input, origin: origin, context: context), captured: captured)
            return
        }
        guard captured, canUseAccessibility, canPost else {
            cancelCodexDraft()
            cancelCodexScroll()
            messages.feedback = L10n.tr(Self.codexCaptureUnavailable)
            return
        }
        switch key {
        case "ok":
            confirmCodexDraft(from: origin)
        case "back":
            cancelCodexDraft()
            messages.feedback = L10n.tr("已取消遥控器发送确认，草稿保留。")
        case "up", "down":
            scrollCodexReply(
                key == "up" ? .scrollUp : .scrollDown,
                button: ButtonInput(code: input, origin: origin),
                captured: captured,
                context: context,
                repeatAfter: powerHoldDelay
            )
        default: break
        }
    }

    private func beginCodexVoice(_ voice: CodexVoicePress, captured: Bool) {
        cancelCodexDraft()
        // F5 is delivered by macOS. The ability to suppress Return only
        // determines whether this press can later authorize sending.
        if !captured, hid.preservesNativeF5, voice.context.matches(foreground()) {
            armMicrophone(input: voice.input, origin: voice.origin, context: voice.context)
        }
        guard !captured, codexCaptureIsCurrent(voice) else {
            messages.feedback = L10n.tr(Self.codexCaptureUnavailable)
            return
        }
        guard let session = codexAccess.session(voice.context), codexDraft.begin(session) else {
            messages.feedback = L10n.tr(Self.codexTargetUnavailable)
            return
        }
        codexVoice = voice
        messages.feedback = nil
        let deadline = ContinuousClock.now + .seconds(120)
        codexDraftTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                guard codexDraft.active, ContinuousClock.now < deadline, codexCaptureIsCurrent(voice) else {
                    cancelCodexDraft()
                    return
                }
                codexDraft.sample()
            }
        }
    }

    private func confirmCodexDraft(from origin: RemoteInputOrigin) {
        guard let voice = codexVoice, voice.origin.endpoint == origin.endpoint,
              codexCaptureIsCurrent(voice) else {
            cancelCodexDraft()
            messages.feedback = L10n.tr("没有可确认发送的遥控器听写草稿。")
            return
        }
        switch codexDraft.confirm() {
        case .unavailable:
            messages.feedback = L10n.tr("没有可确认发送的遥控器听写草稿。")
        case .requested:
            cancelCodexDraft()
            messages.feedback = L10n.tr("已请求 Codex 发送草稿。")
        case .unconfirmed:
            cancelCodexDraft()
            messages.feedback = L10n.tr("无法确认 Codex 是否发送了草稿，请查看对话。")
        }
    }

    func scrollCodexReply(
        _ command: CodexConversationCommand,
        button: ButtonInput,
        captured: Bool,
        context: ForegroundContext,
        repeatAfter: Duration?
    ) {
        cancelCodexScroll()
        guard captured, let origin = button.origin, canUseAccessibility, canPost else {
            messages.feedback = L10n.tr(Self.codexCaptureUnavailable)
            return
        }
        guard context.bundleID == AppTarget.chatGPT.bundleID, context.matches(foreground()),
              let scroll = codexAccess.scroll(context, command), scroll() else {
            messages.feedback = L10n.tr(Self.codexTargetUnavailable)
            return
        }
        messages.feedback = nil
        guard let repeatAfter else { return }
        let task = Task { [weak self] in
            do { try await Task.sleep(for: repeatAfter) } catch { return }
            while !Task.isCancelled {
                guard let self else { return }
                guard isEnabled, canReadKeys, canUseAccessibility, canPost,
                      context.matches(foreground()) else {
                    cancelCodexScroll()
                    return
                }
                guard hid.captures(button.code, from: origin) else {
                    keyboardCaptureChanged(false)
                    return
                }
                guard scroll() else {
                    cancelCodexScroll()
                    messages.feedback = L10n.tr(Self.codexTargetUnavailable)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            }
        }
        codexScroll = (button, task)
    }
}
