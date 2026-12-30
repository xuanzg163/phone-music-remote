import AppKit
import SwiftUI

@main
struct PhoneRemoteApp: App {
    @NSApplicationDelegateAdaptor(PhoneRemoteDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("手机音乐遥控器", systemImage: "waveform") {
            PlaybackMenu(model: PlayerModel.shared) { delegate.showPlayer() }
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开手机音乐遥控器") { delegate.showPlayer() }
                    .keyboardShortcut("0", modifiers: .command)
            }
        }
    }
}

private struct PlaybackMenu: View {
    @ObservedObject var model: PlayerModel
    let open: () -> Void

    var body: some View {
        if let track = model.track {
            Text(track.title).lineLimit(1)
            if !track.artist.isEmpty { Text(track.artist).lineLimit(1) }
        } else {
            Text("手机音乐遥控器 · 等待手机播放")
        }
        Divider()
        control("上一首", "backward.fill", "prev")
        if model.track?.playing == true {
            control("暂停", "pause.fill", "pause")
        } else {
            control("播放", "play.fill", "play")
        }
        control("下一首", "forward.fill", "next")
        if model.track?.liked == true {
            control("取消喜欢", "heart.fill", "unlike")
        } else {
            control("添加喜欢", "heart", "like")
        }
        Divider()
        Button(action: open) { Label("打开主窗口", systemImage: "macwindow") }
        Button("退出手机音乐遥控器") { NSApp.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    private func control(_ title: String, _ icon: String, _ command: String) -> some View {
        // Recheck the action even if the menu has stayed open through a track change.
        let displayed = model.track?.token
        return Button {
            if displayed == model.track?.token, model.can(command) { model.send(command) }
        } label: {
            Label(title, systemImage: icon)
        }
        .disabled(!model.can(command))
    }
}

private final class PhoneRemoteDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var player: NSWindow?
    private let model = PlayerModel.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        let size = NSSize(width: 840, height: 514)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "手机音乐遥控器"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 1)
        let content = PlayerView(model: model)
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        if #available(macOS 13.3, *) { host.safeAreaRegions = [] }
        window.contentView = host
        window.setFrame(NSRect(origin:window.frame.origin, size:size),display:false)
        window.center()
        player = window
        model.radio.select = { [weak self] devices, reply in
            guard let self = self else { reply(nil); return }
            self.choosePhone(devices, reply: reply)
        }
        showPlayer()
        model.start()
    }

    func showPlayer() {
        guard let window = player else { return }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPlayer()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.radio.select = nil
        model.stop()
    }

    private func choosePhone(_ devices: [(UUID, String)], reply: @escaping (UUID?) -> Void) {
        guard let window = player, !devices.isEmpty else { reply(nil); return }
        showPlayer()
        let alert = NSAlert()
        alert.messageText = "选择要连接的手机"
        alert.informativeText = "请确认手机已开启手机音乐遥控器。首次连接时，请在手机上核对两端显示的数字。"
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 310, height: 28))
        for (id, name) in devices {
            let suffix = id.uuidString.suffix(4)
            let label = name.isEmpty ? "手机" : String(name.prefix(48))
            picker.menu?.addItem(withTitle: "\(label)  ·  \(suffix)", action: nil, keyEquivalent: "")
        }
        picker.selectItem(at: 0)
        alert.accessoryView = picker
        alert.addButton(withTitle: "连接")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { result in
            let index = picker.indexOfSelectedItem
            reply(result == .alertFirstButtonReturn && devices.indices.contains(index) ? devices[index].0 : nil)
        }
    }
}
