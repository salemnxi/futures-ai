import Foundation

public enum SourceChoice: String, Codable, CaseIterable, Sendable {
    case none, free, demo, databento, bridge
    public var nameAr: String { switch self { case .none: return "دون مصدر"; case .free: return "أسعار مرجعية مجانية"; case .demo: return "محاكاة تجريبية"; case .databento: return "Databento مباشر"; case .bridge: return "إضافة Bookmap أو ATAS" } }
}
public enum NewsSource: String, Codable, CaseIterable, Sendable { case official, financialJuice }
public struct AppSettings: Codable, Equatable, Sendable {
    public var source: SourceChoice = .free
    public var configs: [String: EngineConfig] = Dictionary(uniqueKeysWithValues: Symbol.allCases.map { ($0.rawValue, EngineConfig.defaults($0)) })
    public var sessions: [SessionDef] = SessionDef.defaults
    public var alerts: Set<AlertKind> = Set(AlertKind.allCases)
    public var newsSource: NewsSource = .official
    public var newsChannel: FinancialJuiceClient.Channel = .calendar
    /// Off until the user turns it on: it sends derived values to Anthropic.
    public var claudeEnabled = false
    public var bridgePort: UInt16 = BridgeServer.defaultPort
    public var levels: [ExternalLevel] = []
    public init() {}
    /// Settings written by an older version keep what they have; new fields get their defaults.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); self.init()
        source = try c.decodeIfPresent(SourceChoice.self, forKey: .source) ?? source; configs = try c.decodeIfPresent([String: EngineConfig].self, forKey: .configs) ?? configs
        sessions = try c.decodeIfPresent([SessionDef].self, forKey: .sessions) ?? sessions; alerts = try c.decodeIfPresent(Set<AlertKind>.self, forKey: .alerts) ?? alerts
        newsSource = try c.decodeIfPresent(NewsSource.self, forKey: .newsSource) ?? newsSource; newsChannel = try c.decodeIfPresent(FinancialJuiceClient.Channel.self, forKey: .newsChannel) ?? newsChannel
        claudeEnabled = try c.decodeIfPresent(Bool.self, forKey: .claudeEnabled) ?? claudeEnabled; bridgePort = try c.decodeIfPresent(UInt16.self, forKey: .bridgePort) ?? bridgePort
        levels = try c.decodeIfPresent([ExternalLevel].self, forKey: .levels) ?? levels
    }
    public static func load() -> AppSettings { (try? Data(contentsOf: AppPaths.settings)).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings() }
    public func save() {
        try? AppPaths.ensure()
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? e.encode(self) { try? d.write(to: AppPaths.settings, options: .atomic); try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.settings.path) }
    }
}
public struct StateFile: Codable, Sendable {
    public var mode: String, feed: String, generatedAt: Int64, markets: [MarketSnapshot], news: [NewsItem], freeQuotes: [FreeQuote]?
}

/// Owns the feed, the two engines and the background services. All engine work runs on one serial queue.
public final class Hub {
    public private(set) var settings: AppSettings
    private let q = DispatchQueue(label: "hub", qos: .userInitiated)
    private var feed: MarketFeed?
    private var engines: [Symbol: MarketEngine] = [:]
    public private(set) var store: Store!
    private var gate = AlertGate()
    private var news: FinancialJuiceClient?, official: OfficialNews?, free: FreeQuotes?
    private var quotes: [Symbol: FreeQuote] = [:], quoteErrors: [Symbol: String] = [:], freeLevels: [Symbol: FreeLevels] = [:]
    private var newsItems: [NewsItem] = []
    private var newsState: FeedState = .idle
    private var inter = IntermarketEngine()
    private var feedState: FeedState = .idle
    private var timer: DispatchSourceTimer?
    private var tick = 0
    private var wasOK: [Symbol: Bool] = [:]
    private var generation = 0
    private var claude: ClaudeClient?
    private var explained: [String: String] = [:]
    private var claudeBusy = false
    private var lastClaude: Int64 = 0

    public struct Output { public var markets: [Symbol: MarketSnapshot]; public var feed: FeedState; public var news: [NewsItem]; public var newsState: FeedState; public var explanations: [String: String]; public var free: [Symbol: FreeQuote] = [:]; public var freeErrors: [Symbol: String] = [:]; public var freeLevels: [Symbol: FreeLevels] = [:] }
    public var onOutput: ((Output) -> Void)?
    public var onNotify: ((AlertEvent) -> Void)?

    public init(settings: AppSettings) { self.settings = settings }

    public func start() { q.async { self.startLocked() } }
    public func apply(_ s: AppSettings) { q.async { self.stopLocked(); self.settings = s; self.startLocked() } }
    public func stop() { q.sync { stopLocked() } }

    private func newEngine(_ s: Symbol) -> MarketEngine {
        let e = MarketEngine(symbol: s, config: settings.configs[s.rawValue], sessions: settings.sessions)
        e.onScenario = { [weak self] in self?.store.save($0) }
        e.onAlert = { [weak self] in self?.alert($0) }
        e.onLog = { [weak self] in self?.store.log("info", "engine", $0) }
        if settings.source != .demo { e.news = newsItems; e.newsConnected = newsState == .connected }
        return e
    }
    private func startLocked() {
        generation += 1
        let gen = generation
        do { try AppPaths.ensure(); store = try Store(url: AppPaths.root.appendingPathComponent(settings.source == .demo ? "demo.sqlite" : "live.sqlite")) }
        catch { feedState = .failed(error.localizedDescription); return }
        gate = AlertGate(enabled: settings.alerts); inter = IntermarketEngine(); wasOK = [:]; explained = [:]; newsItems = []; newsState = .idle
        for s in Symbol.allCases { engines[s] = newEngine(s) }
        store.log("info", "app", "بدء التشغيل: \(settings.source.nameAr)")
        switch settings.source {
        case .none: feed = nil
        case .free:
            // Reference prices only: they are shown, never analysed, so the engines stay empty.
            let f = FreeQuotes(key: Keychain.get(SecretID.twelveData.rawValue), goldKey: Keychain.get(SecretID.goldAPI.rawValue))
            f.onLevels = { [weak self] l in self?.q.async { guard let self, self.generation == gen else { return }; self.freeLevels[l.symbol] = l } }
            f.onQuote = { [weak self] x in self?.q.async { guard let self, self.generation == gen else { return }; self.quotes[x.symbol] = x; self.quoteErrors[x.symbol] = nil } }
            f.onError = { [weak self] s, m in self?.q.async { guard let self, self.generation == gen, self.quoteErrors[s] != m else { return }; self.quoteErrors[s] = m; self.store.log("warn", "free", "\(s.rawValue): \(m)") } }
            f.start(); free = f; feed = nil; feedState = .connected
        case .demo: feed = SimulatedFeed()
        case .databento:
            if let k = Keychain.get(SecretID.databento.rawValue) { feed = DatabentoFeed(key: k) } else { feed = nil; feedState = .failed("أضف مفتاح Databento في الإعدادات") }
        case .bridge:
            do { let b = BridgeServer(port: settings.bridgePort, token: try BridgeServer.loadToken()); b.onLog = { [weak self] m in self?.q.async { self?.store.log("warn", "bridge", m) } }; feed = b }
            catch { feed = nil; feedState = .failed("تعذر إنشاء رمز الجسر") }
        }
        feed?.start(FeedSink(
            events: { [weak self] s, e in self?.q.async { if self?.generation == gen { self?.receive(s, e) } } },
            state: { [weak self] st in self?.q.async { if let self, self.generation == gen, self.feedState != st { self.feedState = st; self.store.log(st == .connected || st == .connecting ? "info" : "warn", "feed", st.nameAr + (st.detail.map { ": \($0)" } ?? "")) } } },
            source: { [weak self] s, i in self?.q.async { if self?.generation == gen { self?.source(s, i) } } },
            related: { [weak self] n, c, t in self?.q.async { if self?.generation == gen { self?.inter.add(n, close: c, minute: t) } } }))
        // The calendar is real in every mode, but simulated prices are never analysed against it.
        let analyse = settings.source != .demo
        let items: ([NewsItem]) -> Void = { [weak self] i in self?.q.async { guard let self, self.generation == gen else { return }; self.newsItems = i; if analyse { self.engines.values.forEach { $0.news = i } } } }
        let state: (FeedState) -> Void = { [weak self] st in self?.q.async { guard let self, self.generation == gen, self.newsState != st else { return }; self.newsState = st; if analyse { self.engines.values.forEach { $0.newsConnected = st == .connected } }; self.store.log(st == .connected || st == .connecting ? "info" : "warn", "news", "الأخبار: " + st.nameAr + (st.detail.map { ": \($0)" } ?? "")) } }
        let breaking: (NewsItem) -> Void = { [weak self] i in self?.q.async { guard let self, self.generation == gen, analyse else { return }; self.alert(AlertEvent(kind: .news, key: i.id, title: "خبر مهم", body: i.title + (i.actual.map { "، الفعلي \($0)" } ?? ""), ts: nowNs(), symbol: nil)) } }
        switch settings.newsSource {
        case .official: let n = OfficialNews(); n.onItems = items; n.onState = state; n.onBreaking = breaking; n.start(); official = n
        case .financialJuice:
            if let k = Keychain.get(SecretID.financialJuice.rawValue) { let n = FinancialJuiceClient(key: k, channel: settings.newsChannel); n.onItems = items; n.onState = state; n.onBreaking = breaking; n.start(); news = n }
            else { newsState = .failed("أضف مفتاح FinancialJuice في الإعدادات") }
        }
        claude = settings.claudeEnabled ? Keychain.get(SecretID.anthropic.rawValue).map { ClaudeClient(key: $0) } : nil
        let t = DispatchSource.makeTimerSource(queue: q)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.onTick() }
        t.resume(); timer = t
    }
    private func stopLocked() {
        generation += 1
        timer?.cancel(); timer = nil; feed?.stop(); feed = nil; news?.stop(); news = nil; official?.stop(); official = nil; free?.stop(); free = nil; quotes = [:]; quoteErrors = [:]; freeLevels = [:]; claude = nil; feedState = .idle
        if let s = store { saveSessions(); s.flush() }
    }
    private func source(_ s: Symbol, _ i: SourceInfo) {
        if let old = engines[s]?.source, old.contract != i.contract { engines[s] = newEngine(s); store.log("info", "contract", "\(s.rawValue): انتقال من \(old.contract) إلى \(i.contract)") }
        guard let e = engines[s] else { return }
        let first = e.source == nil
        e.setSource(i)
        if first, i.kind == .live { e.sessions.restore(store.sessions(contract: i.contract, before: settings.source == .databento ? nowNs() - Int64(23.5 * 3600) * nsPerSec : nowNs())) }
    }
    private func receive(_ s: Symbol, _ ev: [MarketEvent]) {
        for e in ev {
            // A catch-up replays the whole day, so it starts from an empty engine. Otherwise volume would be counted twice.
            if case .backfill(true) = e.kind { let src = engines[s]?.source; engines[s] = newEngine(s); if let src, src.kind == .simulated { engines[s]!.setSource(src) } }
            engines[s]!.process(e)
        }
    }
    private func alert(_ a: AlertEvent) {
        guard gate.allow(a) else { return }
        var x = a; if settings.source == .demo { x.title = "[محاكاة] " + a.title }
        store.save(x); onNotify?(x)
    }
    private func saveSessions() { for e in engines.values { if let s = e.source { store.save(e.sessions.ranges.values.flatMap { $0 }, contract: s.contract) } } }

    private func onTick() {
        tick += 1
        let n = nowNs()
        var snaps: [Symbol: MarketSnapshot] = [:]
        for (s, e) in engines {
            // Lets candles close and windows roll when the market is quiet but the link is alive.
            if e.quality(at: e.now, wallClock: n).ok { e.process(MarketEvent(ts: n + e.clockOffset, recv: 0, kind: .heartbeat)) }
            if tick % 40 == 0 { e.intermarket = inter.snapshot(against: e.b1.closed) }
            let snap = e.snapshot(wallClock: n); snaps[s] = snap
            let ok = snap.quality.ok
            if wasOK[s] == true, !ok {
                store.log("warn", "quality", "\(s.rawValue): \(snap.quality.reasons.joined(separator: "، "))")
                if settings.source == .demo || CMECalendar.state(n).isTrading {
                    alert(AlertEvent(kind: .dataLoss, key: "loss-\(s.rawValue)", title: "\(s.nameAr): توقفت الإشارات", body: snap.quality.reasons.first ?? "", ts: n, symbol: s))
                }
            }
            wasOK[s] = ok
        }
        if tick % 40 == 0 { upcoming(n) }
        // Without a contract feed nothing changes four times a second.
        if (settings.source != .free && settings.source != .none) || tick % 8 == 1 {
            onOutput?(Output(markets: snaps, feed: feedState, news: newsItems, newsState: newsState, explanations: explained, free: quotes, freeErrors: quoteErrors, freeLevels: freeLevels))
        }
        if tick % 4 == 0 { writeState(snaps, n) }
        if tick % 240 == 0 { for (s, m) in snaps { store.save(m.provenance, symbol: s, ts: n) }; saveSessions() }
        explain(snaps, n)
    }
    /// One notice ten minutes before each important release.
    private func upcoming(_ n: Int64) {
        guard settings.source != .demo else { return }
        for x in newsItems where x.isCalendar && x.impact == 1 && x.time > n && x.time - n <= 10 * 60 * nsPerSec {
            alert(AlertEvent(kind: .news, key: "soon-\(x.id)", title: "خبر مهم بعد \((x.time - n) / (60 * nsPerSec) + 1) دقائق", body: "\(x.title)، الساعة \(Fmt.shortTime(x.time)) بتوقيت دبي", ts: n, symbol: nil))
        }
    }
    private func writeState(_ m: [Symbol: MarketSnapshot], _ n: Int64) {
        let f = StateFile(mode: settings.source == .demo ? "simulated" : settings.source == .none ? "no_source" : settings.source == .free ? "free_reference" : "live", feed: feedState.nameAr, generatedAt: n, markets: Symbol.allCases.compactMap { m[$0] }, news: newsItems, freeQuotes: settings.source == .free ? Symbol.allCases.compactMap { quotes[$0] } : nil)
        guard let d = try? JSONEncoder().encode(f) else { return }
        try? d.write(to: AppPaths.state, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: AppPaths.state.path)
    }
    /// One call per active scenario, at most one a minute.
    private func explain(_ m: [Symbol: MarketSnapshot], _ n: Int64) {
        guard let c = claude, !claudeBusy, n - lastClaude > 60 * nsPerSec,
              let s = m.values.first(where: { $0.scenario?.status == .active && explained[$0.scenario!.id] == nil }), let id = s.scenario?.id else { return }
        claudeBusy = true; lastClaude = n
        let gen = generation
        Task {
            let r: Result<String, Error>
            do { r = .success(try await c.explain(s)) } catch { r = .failure(error) }
            q.async {
                self.claudeBusy = false
                guard gen == self.generation else { return }
                switch r { case .success(let t): self.explained[id] = t; case .failure(let e): self.explained[id] = ""; self.store.log("warn", "claude", e.localizedDescription) }
            }
        }
    }
}
