# Infinite Remote v0.0.5

无限遥控器 0.0.5（构建 11）适用于运行 macOS 14 或更新版本的 Apple 芯片 Mac。

- 新增 Finder、Apple Music、QQ 音乐、哔哩哔哩和 IINA 等应用的内置按键映射。遥控器会根据前台应用切换操作，保留用户单独设置的按键。
- 首次引导先验证实体按键，再提供可选的麦克风设置。退出或重新打开 App 前会提示处理未保存的映射，窄窗口也能编辑按键。
- 修复默认语音选择、重复听写和校准时误执行排队动作的问题。设备切换会先保存配置，校准冲突也不会阻断按键诊断。
- 型号包在后台校验和解压。资源库仍能加载旧版已安装的型号。下载校验与缓存目录不符时，会等待订阅刷新并校验更新的型号包。

签名应用内记录了源码提交，可与 GitHub 标签核对。已安装带更新功能的版本时，可从应用菜单或状态栏菜单选择「检查更新…」。

## English

Infinite Remote 0.0.5 (build 11) requires Apple silicon and macOS 14 or later.

- Adds built-in remote mappings for Finder, Apple Music, QQ Music, Bilibili, IINA, and other apps. Controls follow the frontmost app and honor per-button overrides.
- Setup now verifies a physical button before offering optional microphone setup. Quitting or relaunching prompts you about unsaved mappings, and editing remains available in narrow windows.
- Fixes default voice selection, duplicate dictation, and queued actions firing during calibration. Device selection saves before switching, and calibration conflicts leave button diagnostics available.
- Validates and extracts model packages in the background. Previously installed models stay readable. If a download hash differs from the cached catalog, the library waits for a refresh and checks the newer package before installing it.

The signed app records its source commit for comparison with the GitHub release tag. If your installed version supports updates, choose **Check for Updates…** from the app or status menu.
