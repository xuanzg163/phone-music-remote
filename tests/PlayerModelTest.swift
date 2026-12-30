// Run bash tests/test-player-model.sh. No AppKit windows, physical Bluetooth or preferences.
import Foundation

private typealias Message = [String: Any]

private func check(_ passed: @autoclosure () -> Bool, _ reason: String, line: Int = #line) {
    if !passed() {
        FileHandle.standardError.write(Data("PlayerModelTest.swift:\(line): \(reason)\n".utf8))
        exit(1)
    }
}

// Shadow Foundation.UserDefaults only in this test executable.
final class UserDefaults {
    static let standard = UserDefaults()
    private var values = [String: String]()
    func string(forKey key: String) -> String? { values[key] }
    func set(_ value: String, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

final class Radio {
    var retryable = true
    var known = false
    var onLoss: ((String) -> Void)?
    fileprivate var sent: [Message] = []
    fileprivate var pending: [(String, (Data?, String?) -> Void)] = []
    func open(choose: Bool, completion: @escaping (String?, String?) -> Void) {
        known = true
        completion("模拟手机", nil)
    }
    func close() {} // Leave outstanding callbacks available to test late responses.
    func forget() { known = false }
    func request(_ data: Data, completion: @escaping (Data?, String?) -> Void) {
        let body = try! JSONSerialization.jsonObject(with: data) as! Message
        check((body["client"] as? String)?.count == 32, "缺少客户端标识")
        sent.append(body)
        pending.append((body["action"] as! String, completion))
    }
    fileprivate func waitFor(_ action: String) {
        let limit = Date(timeIntervalSinceNow: 3)
        while pending.isEmpty && Date() < limit {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        check(pending.first?.0 == action, "预期 \(action)，收到 \(pending.first?.0 ?? "超时")")
    }
    fileprivate func reply(_ action: String, _ value: Message) {
        waitFor(action)
        pending.removeFirst().1(try! JSONSerialization.data(withJSONObject: value), nil)
    }
}

@main
enum PlayerModelTest {
    private static func key(_ n: Int) -> String { String(format: "%064x", n) }

    private static func snapshot(_ revision: Int, _ number: Int = 1, playing: Bool = true,
                                 liked: Bool = false, ms: Int = 12000) -> Message {
        ["title": "测试曲 \(number)", "artist": "测试歌手", "album": "专辑", "song": key(number),
         "guard": key(revision), "playback": playing ? "播放中" : "已暂停", "state": liked ? "已喜欢" : "未喜欢",
         "positionMs": ms, "durationMs": 90000, "speed": playing ? 1 : 0, "hasCover": false,
         "controls": [playing ? "pause" : "play", "prev", "next", "seek", liked ? "unlike" : "like"]]
    }

    static func main() {
        let model = PlayerModel.shared, radio = model.radio
        model.start()
        model.connect(choose: true)
        radio.reply("hello", ["ready": true])
        radio.reply("read", snapshot(1))
        check(model.connected && model.track?.title == "测试曲 1", "未同步初始歌曲")
        check(model.track?.artist == "测试歌手" && model.can("pause") && !model.can("play"), "初始控制状态不正确")
        check(model.position() >= 12000, "播放进度未读取")

        func perform(_ action: String, _ next: Message, seek: Double? = nil, error: String? = nil) {
            let previous = model.track!.token, count = radio.sent.count
            func click() {
                if let seek = seek { model.seek(seek, token: previous) }
                else { model.send(action) }
            }
            check(model.can(action), "按钮意外不可用：\(action)")
            click()
            click()
            check(radio.sent.count == count + 1 && model.pending == action, "操作被重复发送")
            check(radio.sent.last?["guard"] as? String == previous, "未绑定当前歌曲")
            if let seek = seek {
                let expected = Int(min(89999, max(0, seek)))
                check(radio.sent.last?["positionMs"] as? Int == expected, "进度参数错误")
            }
            radio.reply(action, error.map { ["error": $0] } ?? ["ok": true])
            radio.waitFor("read")
            // The command ACK is not enough. Stay locked until the fresh phone state arrives.
            check(!model.can(action) && !model.pending.isEmpty, "回读完成前已解锁：\(action)")
            click()
            check(radio.sent.count == count + 2, "等待回读时重复发送：\(action)")
            radio.reply("read", next)
            check(model.pending.isEmpty && model.track?.token == next["guard"] as? String, "回读未生效")
            check(radio.pending.isEmpty, "操作后有意外请求")
        }
        perform("pause", snapshot(2, playing: false))
        check(model.position() == 12000 && model.can("play"), "暂停后进度或状态有误")
        perform("seek", snapshot(3, playing: false, ms: 42000), seek: 42000)
        check(model.position() == 42000, "进度未同步")
        perform("seek", snapshot(4, playing: false, ms: 89999), seek: 100000)
        perform("play", snapshot(5))
        perform("next", snapshot(6, 2))
        check(model.track?.title == "测试曲 2", "下一首未刷新")
        let count = radio.sent.count
        model.seek(7000, token: key(5))
        model.seek(.nan, token: key(6))
        model.send("unlike")
        check(radio.sent.count == count, "旧进度、非法进度或不可用红心命令未拦截")
        perform("prev", snapshot(7))
        check(model.track?.title == "测试曲 1", "上一首未刷新")
        perform("like", snapshot(8, liked: true))
        check(model.track?.liked == true && model.can("unlike"), "红心未点亮")
        perform("unlike", snapshot(9))
        check(model.track?.liked == false && model.can("like"), "红心未恢复")
        perform("like", snapshot(10, 2), error: "歌曲已变化")
        check(model.track?.title == "测试曲 2" && model.track?.liked == false, "操作被拒后错误地修改状态")
        check(model.toast.contains("歌曲已变化"), "未展示手机拒绝原因")

        let list = (1...15).map { n -> Message in
            ["title":"歌单 \(n)","id":"row-\(n)","subtitle":"","playable":n != 15,"browsable":true]
        }
        model.loadCatalog()
        radio.reply("catalog",["items":list])
        radio.reply("read", snapshot(10,2))
        check(model.catalog.count==15 && model.can("prev"),"目录读取完成后应显示全部项目")
        check(model.catalog.map(\.title)==(1...15).map{"歌单 \($0)"},"返回顺序有误")
        let row=model.catalog[3], afterLoad=radio.sent.count
        model.audition(model.catalog[14])
        check(!radio.sent.contains{$0["action"] as? String=="playItem"},"浏览和不可用项目不得启动试播")
        model.audition(row)
        model.audition(row)
        check(radio.sent.count==afterLoad+1 && radio.sent.last?["id"] as? String=="row-4","试播选错项目或重复发出")
        radio.reply("playItem",["ok":true,"nextId":"new-row-4"])
        radio.reply("read", snapshot(11,3))
        model.audition(row)
        check(radio.pending.isEmpty && model.catalog[3].id=="new-row-4","旧的目录选择不可重复发送")

        let parent=model.catalog[3]
        model.loadCatalog(parent)
        check(radio.sent.last?["id"] as? String == parent.id && radio.sent.last?["offset"] as? Int == 0, "打开歌单需明确指定目录")
        radio.reply("tracks",["items":[["id":"song-x","title":"歌曲甲","playable":true,"subtitle":"歌手"]],"total":21,"offset":0])
        radio.reply("read",snapshot(11,3))
        check(model.total==21 && model.catalog.first?.title=="歌曲甲" && model.folder?.title=="歌单 4","歌曲目录或总数错误")
        let oldSong=model.catalog[0]
        model.loadCatalog(parent,from:20)
        radio.reply("tracks",["items":[["id":"song-y","title":"歌曲乙","playable":true,"subtitle":"歌手"]],"total":21,"offset":20])
        radio.reply("read",snapshot(11,3))
        model.audition(oldSong)
        check(model.offset==20 && radio.pending.isEmpty,"旧页按钮不得触发播放")
        model.audition(model.catalog[0])
        check(radio.sent.last?["id"] as? String=="song-y","歌曲试播不能使用父级编号")
        radio.reply("playItem",["ok":true,"nextId":"new-song-y","expectedTitle":"测试曲 4"])
        radio.reply("read",snapshot(12,4))
        check(model.can("prev") && model.track?.title=="测试曲 4","曲目试播回读失败")
        perform("pause",snapshot(13,4,playing:false))
        model.audition(model.catalog[0])
        radio.reply("playItem",["ok":true,"nextId":"again-y","expectedTitle":"测试曲 4"])
        radio.reply("read",snapshot(14,4))
        check(model.pending.isEmpty && model.track?.playing==true,"恢复已暂停的同一首歌不应等待切歌")

        let before=radio.sent.count
        model.send("prev")
        radio.waitFor("prev")
        radio.onLoss?("连接中断")
        check(model.catalog.isEmpty,"断开后仍留有目录")
        radio.reply("prev",["ok":true])
        check(model.linking && model.pending.isEmpty && model.track == nil, "断线后应等待自动重连")
        radio.reply("hello",["ready":true])
        radio.reply("read", snapshot(11))
        check(radio.sent[before...].compactMap{$0["action"] as? String}==["prev","hello","read"],
              "重连后只能同步状态，不得重放按键")
        check(model.connected && model.can("prev"),"重连应返回可用状态")

        radio.waitFor("read")
        model.stop()
        radio.reply("read", snapshot(11))
        check(!model.connected && model.track == nil && !model.can("play"), "断线后的迟到响应覆盖状态")
        model.connect(choose:false)
        radio.reply("hello",["ready":true])
        radio.reply("read", snapshot(12))
        radio.onLoss?("连接中断")
        model.stop()
        RunLoop.main.run(until:Date(timeIntervalSinceNow:1.2))
        check(!model.connected && !model.linking && radio.pending.isEmpty,"手动取消后不应继续重连")
        print("PlayerModel 离线测试通过，覆盖播放、进度、红心、目录分页、试播、重复点击及断线重连。")
    }
}
