import AppKit

/// AppKit turns ⌘C, ⌘V, ⌘A and the other editing keys into actions through the main menu. Without
/// one, every text field in the app ignores them. A storyboard or a SwiftUI App supplies this menu;
/// SayChord starts from main.swift, so it builds its own.
@MainActor
enum MainMenu {
    /// `target` answers `openSettings`. Everything else goes to the focused view, its window or the app.
    static func make(target: AnyObject?, openSettings: Selector) -> NSMenu {
        let app = NSMenu(title: "SayChord")
        app.addItem(withTitle: "设置…", action: openSettings, keyEquivalent: ",").target = target
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 SayChord", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 SayChord", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let window = NSMenu(title: "窗口")
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        let main = NSMenu()
        for menu in [app, edit(), window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    /// No targets, so each command reaches whichever field has the focus.
    static func edit() -> NSMenu {
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return edit
    }
}
