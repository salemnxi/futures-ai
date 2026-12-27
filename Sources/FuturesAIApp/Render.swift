import AppKit
import SwiftUI
import SFCore

enum Render {
    static func run(_ dir: String) {
        let app = NSApplication.shared; app.setActivationPolicy(.prohibited); app.appearance = NSAppearance(named: .aqua)
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let m = AppModel(settings: AppSettings())
        // Holds the first snapshot of each kind so the drawings are taken from real engine output.
        m.hub.onOutput = { o in DispatchQueue.main.async { m.out = o } }
        func shot<V: View>(_ v: V, _ name: String, _ w: CGFloat, _ h: CGFloat) {
            let host = NSHostingView(rootView: v.environment(m).themed().frame(width: w, height: h))
            host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            let win = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false); win.contentView = host
            host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.4)); host.layoutSubtreeIfNeeded()
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(w * 2), pixelsHigh: Int(h * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = host.bounds.size; host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
        shot(MainView(), "main-start", 1080, 880)
        var none = AppSettings(); none.source = .none; m.apply(none, save: false); RunLoop.main.run(until: Date().addingTimeInterval(1)); shot(MainView(), "main-nosource", 1080, 1000)
        m.apply(AppSettings(), save: false); RunLoop.main.run(until: Date().addingTimeInterval(6)); shot(MainView(), "main-free", 1080, 880)
        m.symbol = .NQ; shot(MainView(), "main-free-nq", 1080, 880); m.symbol = .GC
        m.simulate(true)
        let end = Date().addingTimeInterval(40)
        while Date() < end, m.out?.markets[.GC]?.quality.ok != true { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
        RunLoop.main.run(until: Date().addingTimeInterval(3))
        shot(MainView(), "main-gc", 1080, 1000)
        m.symbol = .NQ; shot(MainView(), "main-nq", 1080, 1000); m.symbol = .GC
        // A sample scenario for the layout only, from the same engine run on another simulated path.
        if let live = m.out, let s = sample() { var o = live; var k = live.markets[.GC]!; k.scenario = s.scenario; k.zones = s.zones; k.price = s.price; k.sellLiquidity = s.sellLiquidity; k.buyLiquidity = s.buyLiquidity; o.markets[.GC] = k; m.hub.onOutput = nil; RunLoop.main.run(until: Date().addingTimeInterval(0.5)); m.out = o; shot(MainView(), "main-scenario", 1080, 1000)
            shot(DetailsView(tab: .evidence), "details-evidence", 940, 680)
            k.scenario = nil; k.zones = zones() ?? k.zones; o.markets[.GC] = k; m.out = o; shot(MainView(), "main-zones", 1080, 1000)
            k.quality.ok = false; k.zones = EntryZones(blocked: "انقطعت البيانات منذ 21 ثانية"); k.quality.reasons = ["انقطعت البيانات منذ 21 ثانية"]; k.scenario = nil; o.markets[.GC] = k; m.out = o; shot(MainView(), "main-stopped", 1080, 1000); m.out = live }
        for (i, t) in DetailsView.Tab.allCases.enumerated() { shot(DetailsView(tab: t), "details-\(i)", 940, 680) }
        for i in 0..<6 { shot(SettingsView(tab: i), "settings-\(i)", 700, 600) }
        m.hub.stop(); exit(0)
    }
    /// First moment in a simulated run with both zones on screen.
    private static func zones() -> EntryZones? {
        let e = MarketEngine(symbol: .GC); e.setSource(SourceInfo(provider: "محاكاة داخلية", contract: "GC-SIM", kind: .simulated, hasMBO: true))
        let mk = SimMarket(.GC, seed: 11), t0 = nowNs() - nowNs() % (86400 * nsPerSec) - 86400 * nsPerSec * 4
        e.process(mk.snapshot(ts: t0))
        for i in 1..<(20 * 3600) { e.process(mk.step(ts: t0 + Int64(i) * nsPerSec, dt: 1)); if i % 60 == 5 { let z = e.snapshot().zones; if z.buy != nil, z.sell != nil { return z } } }
        return nil
    }
    private static func sample() -> MarketSnapshot? {
        let e = MarketEngine(symbol: .GC); e.setSource(SourceInfo(provider: "محاكاة داخلية", contract: "GC-SIM", kind: .simulated, hasMBO: true))
        let mk = SimMarket(.GC, seed: 11), t0 = nowNs() - 6 * 3600 * nsPerSec
        e.process(mk.snapshot(ts: t0))
        for i in 1..<(6 * 3600) { e.process(mk.step(ts: t0 + Int64(i) * nsPerSec, dt: 1)); if e.scenario?.status == .active { return e.snapshot() } }
        return nil
    }
}
