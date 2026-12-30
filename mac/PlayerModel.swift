import AppKit
import Combine

struct Song: Decodable {
    let title: String, artist: String, album: String, song: String
    let playback: String, state: String
    let controls: [String]
    let positionMs: Double, durationMs: Double, speed: Double
    let hasCover: Bool
    let token: String
    enum CodingKeys: String, CodingKey {
        case title,artist,album,song,playback,state,controls,positionMs,durationMs,speed,hasCover
        case token = "guard"
    }
    var playing: Bool { playback == "播放中" }
    var liked: Bool { state == "已喜欢" }
}

struct LibraryItem: Decodable, Identifiable {
    var id: String
    let title: String, subtitle: String
    let browsable: Bool?
    var playable: Bool
}

final class PlayerModel: ObservableObject {
    static let shared = PlayerModel()
    let radio = Radio()
    @Published private(set) var track: Song?
    @Published private(set) var cover: NSImage?
    @Published private(set) var message = "在 vivo 上开启蓝牙助手，再连接手机。"
    @Published private(set) var toast = ""
    @Published private(set) var device = ""
    @Published private(set) var code = ""
    @Published private(set) var connected = false
    @Published private(set) var linking = false
    @Published private(set) var pending = ""
    @Published private(set) var catalog: [LibraryItem] = []
    @Published private(set) var folder: LibraryItem?
    @Published private(set) var offset = 0
    @Published private(set) var total = 0
    @Published private(set) var libraryStatus = ""
    @Published private(set) var requestedItem = ""
    var known: Bool { radio.known }
    private var generation = 0
    private var failures = 0
    private var started = false
    private var polling: DispatchWorkItem?
    private var clearNotice: DispatchWorkItem?
    private var sampled = 0.0
    private var coverSong = ""
    private var artwork = ""
    private var artworkGuard = ""
    private var artworkSize = 0
    private var recentCovers: [(String, NSImage)] = []
    private var lastCoverAttempt = 0.0
    private var helloStart = 0.0
    private var retryingKnownPhone = false
    private var client: String {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: "phone-client"), value.count == 32 { return value }
        let value = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(value, forKey: "phone-client")
        return value
    }

    func start() {
        guard !started else { return }
        started = true
        radio.onLoss = { [weak self] reason in
            guard let self = self else { return }
            self.lost(reason, retry: self.radio.retryable && (self.connected || (self.retryingKnownPhone && self.code.isEmpty)))
        }
        if known { connect(choose:false) }
    }
    private func reset() {
        generation += 1
        polling?.cancel()
        clearNotice?.cancel()
        connected = false; linking = false
        retryingKnownPhone=false
        clearDownload()
        catalog=[]; folder=nil; total=0; offset=0; libraryStatus=""; requestedItem=""
        track = nil; cover = nil; coverSong = ""; code = ""; device = ""; toast = ""; pending = ""
        radio.close()
    }
    func stop() {
        reset()
        recentCovers.removeAll()
        failures = 0
        message = "已断开连接。需要时可重新连接手机。"
    }
    func forget() {
        stop()
        radio.forget()
        UserDefaults.standard.removeObject(forKey: "phone-client")
        message = "已忘记手机。下次连接需要重新核对数字。"
    }
    private func later(_ seconds: Double, _ block:@escaping ()->Void) {
        polling?.cancel()
        let id = generation
        let item = DispatchWorkItem { [weak self] in
            if self?.generation == id { block() }
        }
        polling = item
        DispatchQueue.main.asyncAfter(deadline: .now()+seconds,execute:item)
    }
    private func lost(_ text:String, retry:Bool) {
        reset()
        if retry && known {
            // A phone may resume minutes later. Retry the connection, never the last command.
            let delays = [1, 3, 8, 15, 30]
            let delay = delays[min(failures, delays.count-1)]
            failures = min(failures+1, delays.count)
            linking = true
            message = "手机暂时没有响应，\(delay) 秒后自动重连。若锁屏后反复断开，请检查手机的后台耗电管理。"
            later(Double(delay)) { [weak self] in self?.connect(choose:false,retrying:true) }
        } else {
            message = text
            failures = 0
        }
    }
    func connect(choose:Bool, retrying:Bool = false) {
        reset()
        if !retrying { failures=0 }
        if choose { recentCovers.removeAll() }
        retryingKnownPhone = !choose && known
        linking=true
        message = choose ? "正在寻找已开启蓝牙助手的手机…" : retrying
            ? "正在重连。请保持手机助手开启，并允许它在后台运行。" : "正在连接上次使用的手机…"
        let id=generation
        radio.open(choose:choose) { [weak self] name,error in
            guard let self=self, id==self.generation else { return }
            guard let name=name else {
                self.lost(error ?? "连接失败，请重新选择手机。", retry:self.retryingKnownPhone && self.radio.retryable)
                return
            }
            self.device = name
            self.message = "正在建立加密连接。如有系统配对提示，请核对后确认。"
            self.helloStart = ProcessInfo.processInfo.systemUptime
            self.hello()
        }
    }
    typealias Response = [String:Any]
    private func call(_ body:Response, completion:@escaping (Response,Data)->Void) {
        var req = body
        req["client"] = client
        guard let bytes=try? JSONSerialization.data(withJSONObject:req) else {return}
        let id=generation
        radio.request(bytes) { [weak self] data,err in
            guard let self=self, id==self.generation else {return}
            guard let data=data, let response=try? JSONSerialization.jsonObject(with:data) as? Response else {
                // Link loss first invalidates generation via onLoss. A live generation
                // can instead be a rejected, unsent request. Don't tear down GATT.
                let failure = err ?? "未收到手机响应，请重试。"
                if self.connected { completion(["error":failure],Data()) }
                else { self.lost(failure,retry:false) }
                return
            }
            completion(response,data)
        }
    }
    private func hello() {
        call(["action":"hello"]) { [weak self] reply,_ in
            guard let self=self else {return}
            if reply["ready"] as? Bool == true {
                self.code="";self.linking=false;self.connected=true
                self.message="正在读取网易云音乐…"
                self.read()
            } else if let digits=reply["code"] as? String, digits.count==6, digits.allSatisfy({$0.isNumber}),
                      (self.code.isEmpty || self.code==digits),
                      ProcessInfo.processInfo.systemUptime-self.helloStart<145 {
                self.code=digits
                self.message="请在手机上核对这六位数字，一致后允许连接。"
                self.later(1.15){[weak self] in self?.hello()}
            } else {
                self.lost(reply["error"] as? String ?? "确认已超时，请重新连接。",retry:false)
            }
        }
    }
    private func read(afterCommand: Bool = false, waitForChangeFrom: String? = nil, checks: Int = 0, expected:String? = nil) {
        guard connected, pending.isEmpty || afterCommand else {return}
        call(["action":"read"]) { [weak self] reply, bytes in
            guard let self=self, self.pending.isEmpty || afterCommand else {return}
            let result=try? JSONDecoder().decode(Song.self,from:bytes)
            // NetEase can acknowledge a skip before it updates MediaMetadata.
            // Poll only; a second skip could miss the desired track.
            let unchanged = waitForChangeFrom != nil && (result == nil || result?.song==waitForChangeFrom)
            let awaitingTitle = expected != nil && (result?.title != expected || result?.playing != true)
            if unchanged || awaitingTitle {
                if checks < (expected == nil ? 4 : 7) {
                    self.later(0.35) { [weak self] in
                        self?.read(afterCommand:true,waitForChangeFrom:waitForChangeFrom,checks:checks+1,expected:expected)
                    }
                    return
                }
                self.notify(self.pending=="playItem" ? "未确认目标歌曲开始播放，请核对手机。" : "网易云尚未切歌，请检查手机播放列表。")
            }
            if afterCommand { self.pending="" }
            guard let s=result, !s.title.isEmpty, s.token.count==64, s.song.count==64 else {
                self.clearDownload()
                self.track=nil; self.cover=nil; self.coverSong=""
                self.message=reply["error"] as? String ?? "请先在手机网易云音乐中播放一首歌。"
                self.later(1.8){[weak self] in self?.read()}
                return
            }
            self.failures=0
            if !self.artworkGuard.isEmpty && self.artworkGuard != s.token { self.clearDownload() }
            if self.track?.song != s.song || !s.hasCover {
                self.cover=nil;self.coverSong="";self.lastCoverAttempt=0
                if s.hasCover,let cached=self.recentCovers.first(where:{$0.0==s.song}) {
                    self.cover=cached.1; self.coverSong=s.song
                }
            }
            self.sampled=ProcessInfo.processInfo.systemUptime
            self.track=s
            self.message=""
            if s.hasCover && self.coverSong != s.song &&
                (self.artworkGuard == s.token || self.sampled-self.lastCoverAttempt>8) {
                self.loadCover(s)
            } else {
                self.later(s.playing ? 0.85 : 1.3){ [weak self] in self?.read() }
            }
        }
    }

    private func clearDownload() {
        artwork=""; artworkGuard=""; artworkSize=0; lastCoverAttempt=0
    }

    private func loadCover(_ s:Song) {
        let offset = artwork.utf8.count
        artworkGuard = s.token
        call(["action":"cover","guard":s.token,"offset":offset]) { [weak self] reply,_ in
            // A button can be queued behind one page. Let it run immediately.
            guard let self=self, self.pending.isEmpty, self.track?.token==s.token else {return}
            let now = ProcessInfo.processInfo.systemUptime
            let part=reply["cover"] as? String ?? ""
            // Android 1.1.x sends a single unpaged response.
            let total=reply["total"] as? Int ?? part.utf8.count
            let start=reply["offset"] as? Int ?? 0
            if !part.isEmpty, start==offset, total<=50000, offset+part.utf8.count<=total,
               offset==0 || self.artworkSize==total {
                self.artworkSize=total
                self.artwork += part
                if self.artwork.utf8.count<total {
                    if now-self.sampled>1.6 { self.read() }
                    else { self.loadCover(s) }
                    return
                }
                if let data=Data(base64Encoded:self.artwork), let image=NSImage(data:data) {
                    self.cover=image; self.coverSong=s.song
                    self.recentCovers.insert((s.song,image),at:0)
                    if self.recentCovers.count>3 {self.recentCovers.removeLast()}
                }
            }
            self.clearDownload()
            self.lastCoverAttempt=now
            self.later(max(0,0.85-(now-self.sampled))) { [weak self] in self?.read() }
        }
    }

    func can(_ action:String) -> Bool {
        connected && pending.isEmpty && track?.controls.contains(action)==true
    }

    func loadCatalog(_ parent:LibraryItem? = nil, from start:Int = 0) {
        guard connected, pending.isEmpty else {return}
        var body:Response=["action":"catalog"]
        if let item=parent {
            guard start>=0, item.browsable==true,
                  folder?.id==item.id || (folder==nil && catalog.contains(where:{$0.id==item.id})) else {return}
            body=["action":"tracks","id":item.id,"offset":start]
        }
        pending="catalog"
        folder=parent; offset=start; total=0
        catalog=[]; libraryStatus=""; toast=""
        polling?.cancel()
        clearDownload()
        call(body) { [weak self] reply,bytes in
            guard let self=self else {return}
            struct Listing: Decodable { let items: [LibraryItem] }
            if let rows=try? JSONDecoder().decode(Listing.self,from:bytes).items,
               rows.count<=200, Set(rows.map(\.id)).count==rows.count,
               rows.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }) {
                self.catalog=rows
                self.total=reply["total"] as? Int ?? rows.count
                if rows.isEmpty { self.libraryStatus=parent==nil ? "手机网易云的「我的」目录为空。" : "网易云未返回这份歌单的曲目。" }
            } else {
                self.libraryStatus=reply["error"] as? String ?? "未能读取列表，请确认安卓助手已更新到 1.4。"
            }
            self.read(afterCommand:true)
        }
    }

    func audition(_ item:LibraryItem) {
        guard connected, pending.isEmpty, let index=catalog.firstIndex(where:{$0.id==item.id}),
              catalog[index].playable else {return}
        pending="playItem"; requestedItem=item.id; toast=""
        polling?.cancel()
        clearDownload()
        let previous=track
        call(["action":"playItem","id":item.id]) { [weak self] reply,_ in
            guard let self=self else {return}
            self.requestedItem=""
            let sent=reply["ok"] as? Bool == true
            if sent, let next=reply["nextId"] as? String, !next.isEmpty, next != item.id {
                self.catalog[index].id=next
            } else {
                self.catalog[index].playable=false
            }
            if !sent { self.notify(reply["error"] as? String ?? "试播未确认，请刷新列表。") }
            let expected=reply["expectedTitle"] as? String
            self.later(0.25) { [weak self] in
                let resuming = previous?.playing == false && expected != nil && previous?.title == expected
                self?.read(afterCommand:true,waitForChangeFrom:sent && !resuming ? previous?.song : nil,expected:sent ? expected : nil)
            }
        }
    }

    func position() -> Double {
        guard let s=track, s.positionMs>=0 else {return 0}
        let delta = max(0,ProcessInfo.processInfo.systemUptime-sampled)
        return min(s.durationMs,max(0,s.positionMs + delta*s.speed*1000))
    }

    private func notify(_ value:String) {
        clearNotice?.cancel()
        toast=value
        let job=DispatchWorkItem { [weak self] in self?.toast="" }
        clearNotice=job
        DispatchQueue.main.asyncAfter(deadline:.now()+2.7,execute:job)
    }

    func send(_ action:String) { send(action,position:nil,token:nil) }
    func seek(_ ms:Double, token:String) { send("seek",position:ms,token:token) }
    private func send(_ action:String,position:Double?,token:String?) {
        guard let s=track,can(action) else {return}
        guard token==nil || token==s.token else {notify("当前歌曲已变化，已取消操作。");return}
        var body:Response=["action":action,"guard":s.token]
        if action=="seek" {
            guard let ms=position,ms.isFinite,s.durationMs>0 else {return}
            body["positionMs"] = Int(min(s.durationMs-1,max(0,ms)))
        }
        clearDownload()
        pending=action
        polling?.cancel()
        call(body){[weak self] result,_ in
            guard let self=self else {return}
            if let value=result["error"] as? String { self.notify(value) }
            else if let value=result["message"] as? String { self.notify(value) }
            else if result["ok"] as? Bool != true {self.notify("手机尚未确认操作。")}
            let skipped=["next","prev"].contains(action) && result["ok"] as? Bool == true
            self.later(skipped ? 0.23 : 0.11){[weak self] in
                self?.read(afterCommand:true,waitForChangeFrom:skipped ? s.song : nil)
            }
        }
    }
}
