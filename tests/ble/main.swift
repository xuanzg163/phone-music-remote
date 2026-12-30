import Foundation
func trace(_ message: String) { print(message) }
func check(_ condition: Bool,_ reason:String) {
    if !condition { trace("FAIL " + reason); exit(1) }
}
func tick(_ delta:Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow:max(0,delta))) }
let slow = CommandLine.arguments[1] == "slow"
let model=PlayerModel.shared
model.start()
let manager=CBCentralManager.latest!
let p=manager.device
manager.ready()
check(p.current=="hello","初次握手")
p.reply(slow ? ["ready":true] : ["ready":true, "maxWrite":160])
var state:[String:Any]=["title":"A","artist":"Demo","album":"","song":String(repeating:"a",count:64),
    "guard":String(repeating:"b",count:64),"playback":"播放中","state":"未喜欢",
    "controls":["prev","next","pause","seek"],"hasCover":true,"positionMs":12000,"durationMs":234000,"speed":1]
p.reply(state)
check(p.current=="cover","请求封面")
var png=Data(base64Encoded:"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
if slow {
    // 1.1.1 device replies in a single 28KB stream. Valid packets keep coming.
    png.append(Data(repeating:0,count:21000-png.count))
    let bytes=try! JSONSerialization.data(withJSONObject:["cover":png.base64EncodedString()],options:[.withoutEscapingSlashes])
    let id=p.id, base=Date()
    for i in stride(from:0,to:bytes.count,by:18) {
        let end=min(i+18,bytes.count)
        tick(13.4*Double(end)/Double(bytes.count)-Date().timeIntervalSince(base))
        if i==6300 { model.send("prev") }
        p.packet(Data([id,(i==0 ? 1:0) | (end==bytes.count ? 2:0)])+bytes[i..<end])
    }
    tick(0.52)
    check(model.connected && CBCentralManager.cancels==0, "封面持续传输时不应主动断开")
    check(!p.actions.contains("prev"),"不得重放已过期的上一首")
    check(p.current=="read","超时后应重新获取状态")
    p.reply(state)
    check(model.can("prev"), "手机恢复后应解锁按钮")
} else {
    let image=png.base64EncodedString(), half=image.count/2
    let first:[String:Any]=["cover":String(image.prefix(half)),"offset":0,"total":image.count]
    p.reply(first)
    check(p.actions.suffix(2).elementsEqual(["cover","cover"]), "正确请求下一片")
    check(p.maxFrame>20 && p.maxFrame<=160,"尊重协商后的蓝牙包长")
    let req=try! JSONSerialization.jsonObject(with:p.bytes) as! [String:Any]
    check(req["offset"] as? Int==half,"分片偏移")
    tick(0.94)
    model.send("prev")
    model.send("prev")
    p.reply(["cover":String(image.dropFirst(half)),"offset":half,"total":image.count])
    check(p.current=="prev" && p.actions.filter{$0=="prev"}.count==1,"上一首应优先于轮询且仅发一次")
    p.reply(["ok":true])
    tick(0.45)
    check(p.current=="read","按键操作后回读")
    p.reply(state)
    check(!model.can("prev"),"切换尚未生效时不应重复点击")
    tick(0.52)
    state["song"]=String(repeating:"c",count:64)
    state["title"]="B"
    state["hasCover"]=false
    p.reply(state)
    check(model.track?.title=="B" && model.cover==nil && model.can("prev"),"切到新曲目，旧封面不能覆盖")
    check(p.actions.filter{$0=="prev"}.count==1,"未响应时只重读，禁止重放")
}
print("PASS " + (slow ? "legacy slow transfer" : "paged control priority"))
