import RemoteCore

@MainActor
extension AgentAction {
    var title: String {
        switch self {
        case .openApp: L10n.tr("打开应用")
        case .openFinder: L10n.tr("打开访达")
        case .openLink: L10n.tr("打开网页")
        case .shortcut(AgentProfile.newChat): L10n.tr("新建对话")
        case .shortcut(AgentProfile.sendDraft): L10n.tr("发送当前草稿")
        case .shortcut(AgentProfile.stop): L10n.tr("停止生成")
        case .shortcut: L10n.tr("应用快捷键")
        case .heldShortcut: L10n.tr("按住应用快捷键")
        case .chatBar: L10n.tr("打开 ChatGPT Chat Bar")
        case .nextAgent: L10n.tr("切换到下一个 Agent")
        case .dictation: L10n.tr("旧版 ChatGPT 听写（可自动发送）")
        case .chatGPTDraft: L10n.tr("ChatGPT 听写草稿")
        case .systemDictation: L10n.tr("macOS 内置听写")
        case .voiceShortcut(.macOS, _): L10n.tr("听写快捷键")
        case let .voiceShortcut(provider, _): provider.title
        case let .finder(command): command.title
        case let .qqMusic(command):
            switch command {
            case .menu, .sidebar: L10n.tr("浏览 QQ 音乐歌单")
            case .up: L10n.tr("选择上一项")
            case .down: L10n.tr("选择下一项")
            case .tracks: L10n.tr("进入歌单曲目")
            case .playSelection: L10n.tr("播放选中曲目")
            case .back: L10n.tr("返回上一级")
            }
        case let .codexConversation(command): command.title
        case let .videoNavigation(command):
            switch command {
            case .nextTitle: L10n.tr("选择下一个视频")
            case .previousTitle: L10n.tr("选择上一个视频")
            case .openTitle: L10n.tr("打开选中的视频")
            case .fullScreen: L10n.tr("切换视频全屏")
            case .nextEpisode: L10n.tr("下一集")
            case .previousEpisode: L10n.tr("上一集")
            }
        case .displaySleep: L10n.tr("显示器休眠")
        case .toggleDisplays: L10n.tr("关闭或恢复显示器")
        case .appleMenu: L10n.tr("打开苹果菜单")
        case .systemShortcut: L10n.tr("macOS 快捷键")
        case let .foregroundKey(keys): keys.label
        case .lockScreen: L10n.tr("锁定屏幕")
        case .showDesktop: L10n.tr("显示桌面")
        case .volumeUp: L10n.tr("提高音量")
        case .volumeDown: L10n.tr("降低音量")
        case .mediaPlayPause: L10n.tr("播放/暂停（媒体键）")
        case .mediaChooser: L10n.tr("媒体应用选择器")
        case .appSwitcher: L10n.tr("切换应用")
        }
    }

    var detail: String? {
        switch self {
        case let .openLink(url): url
        case let .shortcut(keys): keys.label
        case let .voiceShortcut(_, keys): keys.label
        case .chatBar: "⌥Space"
        case let .systemShortcut(keys): keys.label
        case .toggleDisplays: L10n.tr("短按关闭支持的外接屏并调低内置屏亮度，再按恢复")
        case .displaySleep: L10n.tr("唤醒时是否需要密码取决于 macOS 的「锁定屏幕」设置")
        default: nil
        }
    }
}

extension VoiceProvider {
    var title: String {
        switch self {
        case .macOS: L10n.tr("macOS 内置听写")
        case .weType: L10n.tr("无操作")
        }
    }
}

extension FinderCommand {
    var title: String {
        switch self {
        case .up: L10n.tr("向上选择")
        case .down: L10n.tr("向下选择")
        case .left: L10n.tr("向左选择")
        case .right: L10n.tr("向右选择")
        case .pageUp: L10n.tr("上一页")
        case .pageDown: L10n.tr("下一页")
        case .sidebar: L10n.tr("聚焦边栏")
        case .content: L10n.tr("聚焦内容")
        case .open: L10n.tr("打开所选项目")
        case .contextMenu: L10n.tr("弹出项目菜单")
        case .escape: "Esc"
        case .parent: L10n.tr("上一级文件夹")
        case .historyBack: L10n.tr("历史后退")
        }
    }
}
