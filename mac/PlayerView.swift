import SwiftUI
import AppKit

private let coral = Color(red:1,green:0.43,blue:0.39)
private let green = Color(red:0.47,green:0.91,blue:0.69)
private let paper = Color(white:0.98)
private let milk = Color.white.opacity(0.68)

private struct Disc: View {
    var body: some View {
        ZStack {
            Circle().fill(AngularGradient(colors:[.black,Color(white:0.21),.black,Color(white:0.12),.black,Color(white:0.22),.black],center:.center))
            ForEach(1..<25, id:\.self) { i in
                Circle().inset(by:CGFloat(i) * 3.4).stroke(.white.opacity(0.07),lineWidth:0.7)
            }
            Circle().fill(LinearGradient(colors:[coral,.red.opacity(0.7)],startPoint:.topLeading,endPoint:.bottomTrailing))
                .frame(width:82,height:82)
            Circle().stroke(Color.white.opacity(0.34),lineWidth:0.7).frame(width:69,height:69)
            Circle().fill(Color(white:0.12)).frame(width:14,height:14)
        }.frame(width:260,height:260).shadow(color:.black.opacity(0.45),radius:16,y:12)
    }
}

private struct SeekBar: View {
    @ObservedObject var model: PlayerModel
    let track: Song
    @State private var draft: Double?
    @State private var token: String?
    private func clock(_ ms:Double)->String {
        let seconds = Int(max(0,ms)/1000)
        return String(format:"%d:%02d",seconds/60,seconds%60)
    }
    private func bar(_ fraction: Double) -> some View {
        GeometryReader { frame in
            let width = frame.size.width
            let distance = (width-12)*fraction
            ZStack(alignment:.leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height:5)
                Capsule().fill(paper).frame(width:distance+6,height:5)
                Circle().fill(paper).frame(width:12,height:12).offset(x:distance)
            }.frame(height:22)
             .contentShape(Rectangle())
             .gesture(DragGesture(minimumDistance:0)
                .onChanged { p in
                    if token==nil {token=track.token}
                    draft=min(1.0,max(0.0,(p.location.x-6)/(width-12)))
                }
                .onEnded { p in
                    let f=min(1.0,max(0.0,(p.location.x-6)/(width-12)))
                    if let before=token {model.seek(f*track.durationMs,token:before)}
                    draft=nil;token=nil
                })
             .allowsHitTesting(model.can("seek"))
        }.frame(height:22)
    }
    var body: some View {
        TimelineView(.periodic(from:.now, by:0.25)) { _ in
            let f=draft ?? (track.durationMs>0 ? model.position()/track.durationMs : 0)
            VStack(spacing:2) {
                bar(min(1,max(0,f)))
                HStack {
                    Text(track.positionMs<0 ? "--:--" : clock(f*track.durationMs))
                    Spacer()
                    Text(track.durationMs>0 ? clock(track.durationMs) : "--:--")
                }.font(.system(size:12,design:.rounded).monospacedDigit()).foregroundColor(milk)
            }
        }.accessibilityLabel("播放进度")
    }
}

struct PlayerView: View {
    @ObservedObject var model: PlayerModel
    @State private var browsing = false

    private var background: some View {
        ZStack {
            Color(red:0.075,green:0.079,blue:0.112)
            if let image=model.cover {
                Image(nsImage:image).resizable().scaledToFill()
                    .frame(width:950,height:625).blur(radius:68).saturation(1.4).opacity(0.46)
            } else {
                RadialGradient(colors:[Color(red:0.38,green:0.21,blue:0.25),.clear],
                    center:.topLeading,startRadius:0,endRadius:650)
            }
            LinearGradient(colors:[.black.opacity(0.08),Color(red:0.055,green:0.048,blue:0.09).opacity(0.73)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }.frame(width:840,height:514).clipped().allowsHitTesting(false)
    }

    private var header: some View {
        HStack {
            if browsing {
                Button {
                    if model.folder == nil {browsing=false} else {model.loadCatalog()}
                } label:{
                    Label(model.folder == nil ? "返回播放":"我的歌单",systemImage:"chevron.left").padding(.trailing,6)
                }.buttonStyle(.plain).keyboardShortcut(.escape,modifiers:[]).disabled(!model.pending.isEmpty)
                Text(model.folder?.title ?? "我的歌单").font(.system(size:18,weight:.semibold))
                    .lineLimit(1).truncationMode(.middle).help(model.folder?.title ?? "我的歌单")
                if !model.catalog.isEmpty {
                    Text("\(model.total)").font(.system(size:12,weight:.bold,design:.rounded))
                        .padding(.horizontal,8).padding(.vertical,3).background(.white.opacity(0.12),in:Capsule())
                }
                Button {model.loadCatalog(model.folder,from:model.offset)} label:{
                    Image(systemName:"arrow.clockwise").frame(width:30,height:30)
                }.buttonStyle(.plain).help("刷新歌单").accessibilityLabel("刷新歌单").disabled(!model.pending.isEmpty)
                Spacer()
                if let parent=model.folder, model.total>20 {
                    Button {model.loadCatalog(parent,from:max(0,model.offset-20))} label:{
                        Image(systemName:"chevron.left.circle").font(.title3)
                    }.buttonStyle(.plain).disabled(model.offset==0 || !model.pending.isEmpty).accessibilityLabel("上一页")
                    Text("\(model.offset/20+1) / \((model.total+19)/20)").font(.caption.monospacedDigit())
                    Button {model.loadCatalog(parent,from:model.offset+20)} label:{
                        Image(systemName:"chevron.right.circle").font(.title3)
                    }.buttonStyle(.plain).disabled(model.offset+20>=model.total || !model.pending.isEmpty).accessibilityLabel("下一页")
                }
            } else {
                Image(systemName:"waveform").font(.system(size:17,weight:.bold))
                    .frame(width:30,height:30).background(coral,in:RoundedRectangle(cornerRadius:9))
                Text("手机音乐遥控器").font(.system(size:17,weight:.semibold))
                Spacer()
                if model.connected {
                    Button {
                        browsing=true
                        model.loadCatalog()
                    } label:{
                        Label("我的歌单",systemImage:"music.note.list")
                            .font(.system(size:13,weight:.medium)).padding(.horizontal,14).padding(.vertical,8)
                            .background(.white.opacity(0.11),in:Capsule())
                    }.buttonStyle(.plain).disabled(!model.pending.isEmpty).padding(.trailing,12)
                }
            }
            Menu {
                if model.connected || model.linking {
                    Button(model.linking ? "取消连接" : "断开连接"){model.stop()}
                } else if model.known {
                    Button("重新连接"){model.connect(choose:false)}
                }
                Button("选择手机…"){model.connect(choose:true)}
                if model.known {Divider();Button("忘记这台手机"){model.forget()}}
            } label: {
                HStack(spacing:8) {
                    Circle().fill(model.connected ? green : Color.orange).frame(width:7,height:7)
                    Text(model.connected ? model.device : model.linking ? "正在连接" : "蓝牙连接")
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName:"chevron.down").font(.caption2)
                }.font(.system(size:12,weight:.medium)).foregroundColor(.white.opacity(0.86))
                 .padding(.horizontal,13).padding(.vertical,8)
                 .background(.white.opacity(0.09),in:Capsule())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("连接设置").help("管理蓝牙连接")
        }.frame(height:34)
    }

    private var art: some View {
        ZStack {
            if let image=model.cover {
                Image(nsImage:image).resizable().interpolation(.high).scaledToFill()
                    .accessibilityLabel("当前歌曲封面")
            } else {
                LinearGradient(colors:[Color(white:0.21),Color(white:0.095)],startPoint:.topLeading,endPoint:.bottomTrailing)
                Disc()
            }
        }.frame(width:310,height:310)
         .clipShape(RoundedRectangle(cornerRadius:21,style:.continuous))
         .overlay(RoundedRectangle(cornerRadius:21,style:.continuous).stroke(.white.opacity(0.11),lineWidth:0.75))
         .shadow(color:.black.opacity(0.34),radius:22,y:18)
    }

    private func transport(_ s:Song)->some View {
        HStack {
            jump(s,-10)
            Spacer()
            Button {model.send("prev")} label:{Image(systemName:"backward.end.fill").frame(width:39,height:45)}
                .disabled(!model.can("prev")).keyboardShortcut(.leftArrow,modifiers:[]).accessibilityLabel("上一首").help("上一首  ←")
            Spacer()
            Button {model.send(s.playing ? "pause":"play")} label:{
                Image(systemName:s.playing ? "pause.fill" : "play.fill")
                    .font(.system(size:24,weight:.bold)).offset(x:s.playing ? 0 : 2)
                    .foregroundColor(Color(white:0.1)).frame(width:62,height:62).background(paper,in:Circle())
            }.disabled(!model.can(s.playing ? "pause":"play"))
             .keyboardShortcut(.space,modifiers:[]).accessibilityLabel(s.playing ? "暂停":"播放").help("播放或暂停  空格")
            Spacer()
            Button {model.send("next")} label:{Image(systemName:"forward.end.fill").frame(width:39,height:45)}
                .disabled(!model.can("next")).keyboardShortcut(.rightArrow,modifiers:[]).accessibilityLabel("下一首").help("下一首  →")
            Spacer()
            jump(s,10)
        }.buttonStyle(.plain).font(.system(size:23,weight:.medium))
    }

    private func jump(_ s:Song,_ n:Double)->some View {
        Button {model.seek(model.position()+n*1000,token:s.token)} label:{
            Image(systemName:n<0 ? "gobackward.10":"goforward.10")
                .font(.system(size:21)).foregroundColor(milk).frame(width:36,height:45)
        }.disabled(!model.can("seek")).help(n<0 ? "后退 10 秒" : "快进 10 秒")
    }

    private func nowPlaying(_ s:Song) -> some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:7) {
                Image(systemName:s.playing ? "waveform":"pause.fill").foregroundColor(coral)
                Text(s.playing ? "正在播放":"已暂停").foregroundColor(coral)
                Text("·  网易云音乐").foregroundColor(milk)
            }.font(.system(size:13,weight:.medium))
            Spacer().frame(height:16)
            HStack(spacing:14) {
                VStack(alignment:.leading,spacing:8) {
                    Text(s.title).font(.system(size:s.title.count>12 ? 27:34,weight:.bold))
                     .lineLimit(2).minimumScaleFactor(0.73).help(s.title)
                    Text([s.artist,s.album].filter{!$0.isEmpty}.joined(separator:"  ·  "))
                        .font(.system(size:15)).lineLimit(2).foregroundColor(milk)
                }.frame(maxWidth:.infinity,alignment:.leading)
                Button {model.send(s.liked ? "unlike":"like")} label:{
                    Image(systemName:s.liked ? "heart.fill":"heart")
                        .font(.system(size:20,weight:.medium)).foregroundColor(s.liked ? coral : .white)
                        .frame(width:44,height:44)
                        .background(.white.opacity(0.06),in:Circle())
                        .overlay(Circle().stroke(.white.opacity(0.18),lineWidth:1))
                }.buttonStyle(.plain).disabled(!model.can(s.liked ? "unlike":"like"))
                 .keyboardShortcut("l",modifiers:[])
                 .accessibilityLabel(s.liked ? "取消喜欢":"添加喜欢")
                 .help(s.state=="状态未知" ? "手机未提供红心状态" : s.liked ? "取消喜欢  L":"添加喜欢  L")
            }
            Spacer().frame(height:26)
            SeekBar(model:model,track:s).id(s.song)
            Spacer().frame(height:16)
            transport(s)
        }
    }

    private var setup: some View {
        VStack(alignment:.leading,spacing:15) {
            Label("网易云音乐",systemImage:"iphone").font(.headline).foregroundColor(coral)
            Text(!model.code.isEmpty ? "确认连接" : model.linking ? "正在连接" : model.connected ? "等待播放" : "连接手机")
                .font(.system(size:34,weight:.bold))
            Text(model.message).font(.system(size:15)).foregroundColor(milk).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
            if !model.code.isEmpty {
                Text(model.code).font(.system(size:38,weight:.semibold,design:.rounded)).monospacedDigit().tracking(5)
            }
            Button {
                if model.connected || model.linking {model.stop()} else {model.connect(choose:!model.known)}
            } label: {
                Text(model.connected ? "断开连接" : model.linking ? "取消连接" : model.known ? "重新连接" : "连接蓝牙")
                    .font(.system(size:15,weight:.semibold)).padding(.horizontal,23).padding(.vertical,13)
                    .background(model.connected || model.linking ? Color.white.opacity(0.12) : Color(red:0.84,green:0.28,blue:0.26),
                                in:RoundedRectangle(cornerRadius:13))
            }.buttonStyle(.plain).padding(.top,3)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func rowTitle(_ item:LibraryItem) -> some View {
        VStack(alignment:.leading,spacing:1) {
            Text(item.title).font(.system(size:14,weight:.medium)).truncationMode(.middle)
            if !item.subtitle.isEmpty && item.subtitle != item.title {
                Text(item.subtitle).font(.system(size:11)).foregroundColor(milk)
            }
        }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading)
            .help([item.title,item.subtitle].filter{!$0.isEmpty}.joined(separator:" · "))
    }

    private func libraryRow(_ i:Int, _ item:LibraryItem) -> some View {
        let number = model.offset+i+1
        return HStack(spacing:10) {
            Text(String(format:"%02d",number)).font(.system(size:12,design:.rounded).monospacedDigit())
                .foregroundColor(milk).frame(width:28)
            if item.browsable==true && model.folder==nil {
                Button {model.loadCatalog(item)} label:{
                    HStack {
                        rowTitle(item)
                        Image(systemName:"chevron.right").font(.caption).foregroundColor(milk)
                    }.frame(height:40).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!model.pending.isEmpty)
                    .accessibilityLabel("查看歌单 \(item.title)").help("查看歌曲")
            } else {rowTitle(item)}
            Button {model.audition(item)} label:{
                Image(systemName:model.requestedItem==item.id ? "ellipsis":"play.fill")
                    .font(.system(size:12)).frame(width:28,height:28)
                    .foregroundColor(item.playable ? coral:milk).background(.white.opacity(0.08),in:Circle())
            }.buttonStyle(.plain).disabled(!model.pending.isEmpty || !item.playable)
                .accessibilityLabel("试播第 \(number) 项")
                .help(item.playable ? "在手机上试播，可能切换播放队列":"无法试播，可尝试刷新歌单")
        }.padding(.horizontal,11).frame(height:42)
            .background(.white.opacity(0.069),in:RoundedRectangle(cornerRadius:10))
    }

    @ViewBuilder private var library:some View {
        if model.catalog.isEmpty {
            VStack(spacing:16) {
                if model.pending=="catalog" {
                    ProgressView().controlSize(.small)
                    Text(model.folder==nil ? "正在读取手机上的歌单…" : "正在读取歌单中的歌曲…")
                } else {
                    Image(systemName:"music.note.list").font(.system(size:30)).foregroundColor(coral)
                    Text(model.libraryStatus)
                    Button("重新读取"){model.loadCatalog(model.folder,from:model.offset)}.disabled(!model.pending.isEmpty)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        } else {
            let items=model.catalog
            let mid=(items.count+1)/2
            ScrollView {
                HStack(alignment:.top,spacing:16) {
                    ForEach(0..<2,id:\.self) { col in
                        VStack(spacing:4) {
                            ForEach((col*mid)..<min((col+1)*mid,items.count),id:\.self) { i in
                                libraryRow(i,items[i])
                            }
                        }.frame(maxWidth:.infinity)
                    }
                }
            }.id(model.offset).padding(.vertical,14)
        }
    }

    var body: some View {
        VStack(spacing:0) {
            header
            if browsing && model.connected {library}
            else {
                Spacer()
                HStack(spacing:56) {
                    art
                    if let song=model.track {nowPlaying(song)} else {setup}
                }.padding(.horizontal,8)
                Spacer()
            }
            HStack {
                if browsing,let song=model.track {
                    Label(song.title,systemImage:song.playing ? "waveform":"pause.fill").lineLimit(1)
                } else {
                    Label("声音由手机播放",systemImage:"headphones")
                }
                Spacer()
                if model.pending=="catalog" {
                    Text("网易云音乐 · 我的")
                } else if model.pending=="playItem" {
                    Text("正在等手机确认试播…")
                } else if model.pending=="prev" || model.pending=="next" {
                    Text(model.pending=="prev" ? "正在切到上一首…" : "正在切到下一首…")
                } else if !model.toast.isEmpty {
                    Text(model.toast).foregroundColor(paper).lineLimit(2)
                } else if browsing {
                    Text(model.folder==nil ? "点歌单名查看歌曲，点播放按钮试播首曲" : "试播会在手机上进行，可能切换播放队列").fixedSize()
                } else if model.track != nil {
                    Text("空格  播放 / 暂停       ←  →  切歌       L  喜欢")
                }
            }.font(.system(size:12)).foregroundColor(Color.white.opacity(0.6)).frame(height:24)
        }.padding(.horizontal,38).padding(.top,36).padding(.bottom,23)
         .frame(width:840,height:514).background(background)
         .foregroundColor(paper).preferredColorScheme(.dark)
         .onChange(of:model.connected) {connected in if !connected {browsing=false}}
    }
}
