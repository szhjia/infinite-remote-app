import SwiftUI

struct SetupButtonStep: View {
    enum Feedback: Equatable {
        case unavailable, waiting, pressed(String), verified(String?)

        @MainActor init(model: RemoteModel, readiness: SetupReadiness) {
            if !readiness.canTestButtons {
                self = .unavailable
            } else if let id = model.pressedHardwareKey, let key = model.keys.first(where: { $0.id == id }) {
                self = .pressed(key.name)
            } else if readiness.verifiedInput {
                self = .verified(model.diagnosticKeyName)
            } else {
                self = .waiting
            }
        }

        var message: String {
            switch self {
            case .unavailable: L10n.tr("请返回上一步检查连接和权限。")
            case .waiting: L10n.tr("请按下并松开一个实体按键。")
            case let .pressed(key): L10n.format("已按下「%@」，松开以验证。", key)
            case let .verified(key?): L10n.format("已验证「%@」的按下和松开", key)
            case .verified(nil): L10n.tr("此遥控器已通过按键测试。")
            }
        }

        var symbol: String {
            switch self {
            case .unavailable: "exclamationmark.circle"
            case .waiting: "button.programmable"
            case .pressed: "hand.tap.fill"
            case .verified: "checkmark.circle.fill"
            }
        }
    }

    let model: RemoteModel
    let readiness: SetupReadiness
    let configureMicrophone: () -> Void

    var body: some View {
        let feedback = Feedback(model: model, readiness: readiness)
        VStack(spacing: 14) {
            Image(systemName: feedback.symbol)
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(readiness.canFinish ? Color.green : Color.accentColor)
                .accessibilityHidden(true)
            Text(feedback.message)
                .font(.title2.bold())
                .accessibilityAddTraits(.updatesFrequently)
            if readiness.canTestButtons {
                Text(L10n.tr("正在测试按键 · 动作暂停")).foregroundStyle(.secondary)
            }
            if readiness.canFinish, model.supportsRemoteMicrophone {
                Button(L10n.tr("设置遥控器麦克风…")) {
                    model.setDiagnosing(false, for: .setup)
                    configureMicrophone()
                }
                .padding(.top, 4)
            }
        }
        .multilineTextAlignment(.center)
        .onAppear { model.setDiagnosing(true, for: .setup) }
        .onDisappear { model.setDiagnosing(false, for: .setup) }
    }
}
