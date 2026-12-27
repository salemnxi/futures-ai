import Foundation

public enum LiquidityState: String, Codable, Sendable {
    case new, stable, growing, pulling, filling
    public var nameAr: String {
        switch self { case .new: return "جديدة"; case .stable: return "مستقرة"; case .growing: return "متزايدة"; case .pulling: return "تُسحب"; case .filling: return "تُنفّذ" }
    }
}
public struct LiquidityLevel: Codable, Sendable, Identifiable, Equatable {
    public var side: Side
    public var price: Double
    public var size: Int
    public var orders: Int
    public var distance: Double
    public var state: LiquidityState
    public var id: String { "\(side.rawValue)\(price)" }
}
public struct PressureWindow: Codable, Sendable, Equatable {
    public var minutes: Int
    public var buy: Int
    public var sell: Int
    /// Volume whose aggressor the source did not report. Counted, never assigned.
    public var unknown: Int
    /// Seconds of data inside the window (less than minutes*60 right after start).
    public var coveredSec: Int
    public var prevBuyShare: Double?
    public var buyShare: Double? { buy + sell > 0 ? Double(buy) / Double(buy + sell) : nil }
    public var complete: Bool { coveredSec >= minutes * 60 - 2 }
}
public enum BreakState: String, Codable, Sendable {
    case none, running, broken, rejected
    public var nameAr: String {
        switch self { case .none: return "لم يُخترق"; case .running: return "قيد التشكل"; case .broken: return "مخترق"; case .rejected: return "اختراق ثم رفض" }
    }
}
public struct SessionRange: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nameAr: String
    public var start: Int64
    public var end: Int64
    public var high: Double
    public var low: Double
    public var highState: BreakState
    public var lowState: BreakState
    /// false when the data does not cover the session from its start.
    public var complete: Bool
    public var active: Bool
}
public enum ScenarioStatus: String, Codable, Sendable {
    case waiting, incomplete, active, cancelled, completed
    public var nameAr: String {
        switch self {
        case .waiting: return "انتظار"
        case .incomplete: return "تأكيد غير مكتمل"
        case .active: return "سيناريو نشط"
        case .cancelled: return "ملغى"
        case .completed: return "بلغ الهدف"
        }
    }
}
public enum EvidenceGroup: String, Codable, Sendable { case location, structure, flow, liquidity, context }
public struct Evidence: Codable, Sendable, Equatable {
    public var name: String
    public var group: EvidenceGroup
    public var met: Bool
    public var required: Bool
    public init(_ name: String, _ group: EvidenceGroup, _ met: Bool, required: Bool = false) {
        self.name = name; self.group = group; self.met = met; self.required = required
    }
}
public struct PriceTarget: Codable, Sendable, Equatable {
    public var price: Double
    /// Which computed level this is. A target always has one.
    public var basis: String
}
public struct Scenario: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var symbol: Symbol
    public var strategy: StrategyID
    public var direction: Direction
    public var status: ScenarioStatus
    public var entryLow: Double
    public var entryHigh: Double
    public var invalidation: Double
    public var targets: [PriceTarget]
    public var reason: String
    public var statusNote: String?
    public var evidence: [Evidence]
    public var newsWarning: String?
    public var createdAt: Int64
    public var updatedAt: Int64
    public var activatedAt: Int64?
    public var sessionID: String?
    public var trending: Bool
}
public struct ProvenanceItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var value: String
    public var source: String
    public var method: String
    public var eventTime: Int64
}
public struct DataQuality: Codable, Sendable, Equatable {
    public var ok: Bool
    public var reasons: [String]
    public var latencyMs: Double?
    public var lastEvent: Int64
    public var lastRecv: Int64
}
public struct ProfileSnapshot: Codable, Sendable, Equatable {
    public var poc: Double, vah: Double, val: Double, vwap: Double
    public var volume: Int
}
public struct FlowSnapshot: Codable, Sendable, Equatable {
    public var delta1m: Int = 0
    public var cvd: Int = 0
    public var stackedBuy: [Double] = []
    public var stackedSell: [Double] = []
    public var absorptions: [FlowMark] = []
    public var icebergs: [FlowMark] = []
    public var sweeps: [FlowMark] = []
    public var divergences: [FlowMark] = []
    public var topExecuted: [FlowMark] = []
}
public struct FlowMark: Codable, Sendable, Equatable, Identifiable {
    public var price: Double
    public var size: Int
    public var direction: Direction
    public var ts: Int64
    /// true when the value is inferred by an algorithm and not reported by the exchange.
    public var estimated: Bool
    public var note: String
    public var id: String { "\(ts)-\(price)-\(note)" }
}
public struct ContextSnapshot: Codable, Sendable, Equatable {
    public var trend5: Int = 0, trend15: Int = 0, trend60: Int = 0
    public var atr1: Double?, atr5: Double?, atr15: Double?
    public var efficiency: Double?
    public var momentum: Double?
    public var marketState: String = "بيانات غير كافية"
    public var intermarket: [RelatedMarket] = []
    public var riskNotes: [String] = []
}
public struct RelatedMarket: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var changePct: Double
    public var correlation: Double?
    public var samples: Int
}
public struct NewsItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var country: String
    public var time: Int64
    public var impact: Int
    public var actual: String?
    public var forecast: String?
    public var previous: String?
    public var source: String
    public var isCalendar: Bool
    public var url: String? = nil
    public init(id: String, title: String, country: String, time: Int64, impact: Int, actual: String? = nil, forecast: String? = nil, previous: String? = nil, source: String, isCalendar: Bool) {
        self.id = id; self.title = title; self.country = country; self.time = time; self.impact = impact
        self.actual = actual; self.forecast = forecast; self.previous = previous; self.source = source; self.isCalendar = isCalendar
    }
}
public struct ExternalLevel: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(instrument)-\(name)-\(price)" }
    public var instrument: String
    public var name: String
    public var price: Double
}

/// Visible resting orders near the price: how much waits to buy against how much waits to sell. Not executed volume.
public struct BookPressure: Codable, Sendable, Equatable {
    public var bid: Int, ask: Int
    /// Distance from the price on each side that was counted. The same on both sides.
    public var range: Double
    /// Average buy share of the last ten seconds, and of the ten seconds a minute earlier.
    public var buyShare: Double, before: Double?
}
public struct MarketSnapshot: Codable, Sendable, Equatable {
    public var symbol: Symbol
    public var source: SourceInfo?
    public var quality: DataQuality
    public var price: Double?
    public var bid: Double?
    public var ask: Double?
    public var changePct: Double?
    public var changeBasis: String?
    public var sellLiquidity: [LiquidityLevel]
    public var buyLiquidity: [LiquidityLevel]
    public var bookCoverage: String?
    public var bookPressure: BookPressure?
    public var pressure: [PressureWindow]
    public var sessions: [SessionRange]
    public var extendedSessions: [SessionRange]
    public var profile: ProfileSnapshot?
    public var flow: FlowSnapshot
    public var context: ContextSnapshot
    public var scenario: Scenario?
    public var zones: EntryZones
    public var provenance: [ProvenanceItem]
    /// Estimated exchange clock minus local clock, ns. Countdown timers use it.
    public var clockOffset: Int64
    public var generatedAt: Int64
}
