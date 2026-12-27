import AppKit
import Observation
import SwiftUI
import UserNotifications
import SFCore

@Observable final class AppModel {
    static let shared = AppModel()
    var symbol: SFCore.Symbol = .GC
    var pressureWindow = 5
    var out: Hub.Output?
    var settings: AppSettings
    /// Simulation runs only after the user starts it, and never survives a restart.
    private(set) var simulating = false
    var notificationsDenied = false
    @ObservationIgnored let hub: Hub
    @ObservationIgnored private let notifier = Notifier()

    init(settings s: AppSettings = .load()) { var s = s; if s.source == .demo { s.source = .none }; settings = s; hub = Hub(settings: s) }
    var market: MarketSnapshot? { out?.markets[symbol] }
    var isDemo: Bool { simulating }
    var noSource: Bool { !simulating && settings.source == .none }
    var isFree: Bool { !simulating && settings.source == .free }
    var upcoming: [NewsItem] { let n = nowNs(); return (out?.news ?? []).filter { $0.isCalendar && $0.time > n } }
    var headlines: [NewsItem] { (out?.news ?? []).filter { !$0.isCalendar }.sorted { $0.time > $1.time }.prefix(8).map { $0 } }
    /// Real mode while the exchange is closed: nothing counts down and old prices are marked as old.
    var closed: CMECalendar.State? { let c = CMECalendar.state(nowNs()); return simulating || c.isTrading ? nil : c }
    var feed: FeedState { out?.feed ?? .connecting }

    func start() {
        hub.onOutput = { [weak self] o in DispatchQueue.main.async { self?.out = o } }
        hub.onNotify = { [weak self] a in self?.notifier.post(a) }
        notifier.ask { [weak self] ok in DispatchQueue.main.async { self?.notificationsDenied = !ok } }
        hub.start()
    }
    func apply(_ s: AppSettings, save: Bool = true) {
        if s.source != settings.source { simulating = false }
        settings = s; if save { s.save() }; restart()
    }
    func simulate(_ on: Bool) { simulating = on; restart() }
    /// A new key takes effect at once.
    func reconnect() { restart() }
    private func restart() { out = nil; var s = settings; if simulating { s.source = .demo }; hub.apply(s) }
    func source(of id: String) -> String {
        guard let p = market?.provenance.first(where: { $0.id == id }) else { return "" }
        return "\(p.source)\n\(p.method)\n\(Fmt.dateTime(p.eventTime)) دبي"
    }
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// The notification center needs an app bundle; a bare binary has none.
    private var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }
    func ask(_ done: @escaping (Bool) -> Void) {
        guard let c = center else { return done(false) }
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in done(ok) }
    }
    func post(_ a: AlertEvent) {
        guard let c = center else { return }
        let n = UNMutableNotificationContent()
        n.title = a.title; n.body = a.body; n.threadIdentifier = a.symbol?.rawValue ?? a.kind.rawValue
        if a.kind == .scenarioReady || a.kind == .dataLoss { n.sound = .default }
        c.add(UNNotificationRequest(identifier: "\(a.key)-\(a.ts)", content: n, trigger: nil))
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}
