import SwiftUI
import AVFoundation
import Observation

extension Article {
    func attachment(_ link:String, library:LocalLibrary?, type:String) -> LibraryAsset? {
        guard !link.isEmpty, let library else { return nil }
        for doc in documents {
            if let path = LibraryAsset.resolve(link,from:doc.path), let asset = library.asset(path),asset.mime.hasPrefix(type) { return asset }
        }
        return nil
    }
    func track(_ library:LocalLibrary?) -> LibraryAsset? {
        attachment(meta.audio,library:library,type:"audio/") ?? attachment(meta.audio,library:library,type:"video/")
    }
}

@MainActor @Observable final class ShelfAudio {
    private var defaults:UserDefaults?
    private var key = ""
    private var saved:[String:Double] = [:]
    private var media:LibraryMedia?
    private var clock:Task<Void,Never>?
    var active:String?
    var position = 0.0
    var duration = 0.0
    private(set) var playbackID = UUID()
    var playing = false
    var failure:String?
    private var rates: [String:Float] = [:]
    func playbackRate(for id:String) -> Float { rates[id] ?? 1 }

    func configure(_ defaults:UserDefaults?,key:String) {
        self.defaults = defaults
        self.key = key
        saved = (defaults?.dictionary(forKey:key) as? [String:Double] ?? [:]).filter { $0.value.isFinite && $0.value>=0 && $0.value<864000 }
    }
    func restore(_ items:[Article]) {
        if let hash = defaults?.string(forKey:key+".last"), (saved[hash] ?? 0)>0,
           let x = items.first(where:{ LibraryWriter.hash($0.id)==hash }) {
            active = x.id
            position = saved[hash] ?? 0
            duration = Double(x.meta.seconds)
            if duration>0 && position>=duration { position=0 }
        }
    }
    func elapsed(_ x:Article) -> Double {
        x.id == active ? position : saved[LibraryWriter.hash(x.id)] ?? 0
    }
    private func persist() {
        guard let active else { return }
        let hash = LibraryWriter.hash(active)
        saved[hash] = position
        defaults?.set(saved,forKey:key)
        defaults?.set(hash,forKey:key+".last")
    }
    func dismiss() {
        close()
        defaults?.removeObject(forKey:key+".last")
    }
    func close() {
        persist()
        media?.player.pause()
        clock?.cancel()
        media = nil; active = nil; playing = false; clock = nil; duration=0; position=0
    }
    func seek(_ time:Double) {
        guard time.isFinite else { return }
        position = max(0,duration>0 ? min(time,duration) : time)
        media?.player.seek(to:CMTime(seconds:position,preferredTimescale:600))
        persist()
    }
    func seek(_ article:Article, to time:Double, duration total:Double) {
        guard time.isFinite else { return }
        if active != article.id {
            close()
            active = article.id
            duration = total
        }
        seek(time)
    }
    func cyclePlaybackRate(for id:String) {
        let previous = playbackRate(for: id)
        let playbackRate:Float = previous >= 2 ? 1 : previous + 0.25
        rates[id] = playbackRate
        guard active == id, let player = media?.player else { return }
        player.defaultRate = playbackRate
        if playing { player.rate = playbackRate }
    }
    func toggle(_ x:Article,library:LocalLibrary?,start:Double? = nil) {
        failure = nil
        if active == x.id && playing && start == nil {
            media?.player.pause(); playing = false; persist(); return
        }
        if active != x.id || media == nil {
            guard let asset = x.track(library), let stream = try? LibraryMedia(asset) else {
                failure = "音轨不可用，请检查附件。"; return
            }
            let initial = elapsed(x)
            close()
            media = stream; active = x.id; duration = Double(x.meta.seconds)
            seek(start ?? initial)
            clock = Task { [weak self,weak stream] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(500)) } catch { return }
                    guard let self, let player = stream?.player, let item = player.currentItem else { return }
                    if item.status == .failed {
                        self.failure = "当前音轨无法解码。"; self.close(); return
                    }
                    guard self.playing,item.status == .readyToPlay else { continue }
                    if item.duration.seconds.isFinite { self.duration = item.duration.seconds }
                    let t = player.currentTime().seconds
                    guard t.isFinite else { continue }
                    if self.duration>0 && t>=self.duration-0.05 {
                        player.pause()
                        self.playing = false; self.seek(0); continue
                    }
                    let changed = Int(self.position/5) != Int(t/5)
                    self.position = t
                    if changed { self.persist() }
                }
            }
        } else if let start { seek(start) }
        media?.player.defaultRate = playbackRate(for:x.id)
        playbackID = UUID()
        media?.player.play(); playing = true
    }
}

// Keep AppKit tracking, focus, VoiceOver and the platform thumb. AVPlayer only
// seeks on release so its clock never fights the user during a drag.
struct PlaybackSlider:NSViewRepresentable {
    let time:Double
    let duration:Double
    let color:Color
    @Binding var preview:Double?
    let commit:(Double)->Void

    final class Track:NSSliderCell {
        override func drawBar(inside rect:NSRect, flipped:Bool) {
            guard let slider = controlView as? NSSlider, isEnabled else {
                super.drawBar(inside:rect,flipped:flipped)
                return
            }
            let knob=knobRect(flipped:flipped)
            let bar=NSRect(x:rect.minX,y:knob.midY-2,width:rect.width,height:4)
            let path=NSBezierPath(roundedRect:bar,xRadius:2,yRadius:2)
            NSColor.secondaryLabelColor.withAlphaComponent(0.25).setFill()
            path.fill()
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            (slider.trackFillColor ?? NSColor.controlAccentColor).setFill()
            NSRect(x:bar.minX,y:bar.minY,width:max(0,knob.midX-bar.minX),height:4).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    final class Control:NSSlider {
        var trackingPosition = false
        var changed:((Double,Bool)->Void)?
        override func mouseDown(with event:NSEvent) {
            guard isEnabled else { return }
            trackingPosition = true
            super.mouseDown(with:event)
            trackingPosition = false
            changed?(doubleValue,true)
        }
        @objc func updateTime() { changed?(doubleValue,!trackingPosition) }
        override func keyDown(with event:NSEvent) {
            guard isEnabled, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isDisjoint(with:[.command,.control,.option]),
                  event.keyCode==123 || event.keyCode==124 else { super.keyDown(with:event); return }
            doubleValue = min(maxValue,max(minValue,doubleValue+(event.keyCode==123 ? -5:5)))
            updateTime()
        }
    }
    func makeNSView(context:Context)->Control {
        let slider=Control()
        slider.cell=Track()
        slider.sliderType = .linear
        slider.target=slider
        slider.action=#selector(Control.updateTime)
        slider.isContinuous=true
        slider.minValue=0
        slider.setAccessibilityLabel("收听位置")
        slider.setContentHuggingPriority(.defaultLow,for:.horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return slider
    }
    func updateNSView(_ slider:Control,context:Context) {
        slider.isEnabled=duration>0
        slider.trackFillColor=NSColor(color)
        slider.changed = { value,done in
            preview = done ? nil:value
            if done { commit(value) }
        }
        if !slider.trackingPosition {
            slider.maxValue=max(duration,1)
            slider.doubleValue=min(time,slider.maxValue)
        }
        slider.setAccessibilityValueDescription(ShelfPlayer.stamp(slider.doubleValue)+" / "+ShelfPlayer.stamp(duration))
    }
}

struct ShelfPlayer:View {
    let workspace:Workspace
    let article:Article
    let mini:Bool
    @State private var preview:Double?
    @Environment(ReaderPreferences.self) var prefs
    var body:some View {
        let audio = workspace.catalog.audio
        let current = audio.active == article.id
        let playing = current && audio.playing
        let total = current && audio.duration>0 ? audio.duration : Double(article.meta.seconds)
        let time = audio.elapsed(article)
        HStack(spacing:mini ? 7:12) {
            Button { audio.toggle(article,library:workspace.local) } label:{
                Image(systemName:playing ? "pause.fill":"play.fill").font(.system(size:mini ? 11:14))
                    .frame(width:mini ? 28:37,height:mini ? 28:37)
                    .foregroundStyle(Theme.onControl).background(prefs.control,in:Circle())
            }.buttonStyle(.plain).accessibilityLabel(playing ? "暂停":"播放")
            Text(Self.stamp(preview ?? time))
                .frame(minWidth:total>=6000 ? 41:34,alignment:.trailing)
            PlaybackSlider(time:time,duration:total,color:prefs.control,preview:$preview) { value in
                audio.seek(article, to:value, duration:total)
            }.frame(height:28).id(article.id)
            Text(total>0 ? Self.stamp(total):"--:--")
        }.font(.system(size:12).monospacedDigit()).foregroundStyle(Theme.muted)
    }
    static func stamp(_ t:Double)->String {
        String(format:"%d:%02d",Int(t)/60,Int(t)%60)
    }
}
