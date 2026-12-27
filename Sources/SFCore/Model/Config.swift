import Foundation

public enum StrategyID: String, Codable, CaseIterable, Sendable {
    case absorptionReversal, failedBreakout, vwapReclaim, trendPullback, sweepReversal, openingRangeBreakout, sessionRejection
    public var nameAr: String {
        switch self {
        case .absorptionReversal: return "انعكاس الامتصاص"
        case .failedBreakout: return "اختراق فاشل"
        case .vwapReclaim: return "استعادة VWAP"
        case .trendPullback: return "ارتداد مع الاتجاه"
        case .sweepReversal: return "انعكاس سحب السيولة"
        case .openingRangeBreakout: return "اختراق نطاق الافتتاح"
        case .sessionRejection: return "رفض قمة أو قاع جلسة"
        }
    }
}

/// Every threshold the engines use, per instrument. Defaults are starting points, not calibrated values:
/// `calibratedFrom` stays nil until a calibration run on licensed historical data writes it.
public struct EngineConfig: Codable, Sendable, Equatable {
    public var enabled: Set<StrategyID> = Set(StrategyID.allCases)
    public var staleAfterSec: Double = 15
    public var maxLatencySec: Double = 3
    public var minHistoryMinutes: Int = 60
    /// Off only for back tests on trade-only files, where liquidity evidence cannot exist.
    public var requireBook: Bool = true

    public var absorptionWindowSec: Int = 60
    public var absorptionVolumeMultiple: Double = 4
    public var stackedImbalanceRatio: Double = 3
    public var stackedImbalanceCount: Int = 3
    public var sweepReturnSec: Int = 180
    public var failedBreakoutMinutes: Int = 15
    public var openingRangeMinutes: Int = 15

    /// Share of aggressive volume (0...1) in the scenario direction that counts as flow confirmation.
    public var pressureConfirm: Double = 0.55
    /// Opposite share that vetoes a scenario.
    public var pressureVeto: Double = 0.62
    public var minEvidenceGroups: Int = 3
    public var minRewardRisk: Double = 1.0
    public var stopBufferATR: Double = 0.25
    public var maxStopATR: Double = 2.5
    public var newsBlockBeforeMin: Double = 10
    public var newsBlockAfterMin: Double = 5
    public var maxScenarioMinutes: Int = 60
    public var setupExpiryMinutes: Int = 10

    public var commissionPerSide: Double = 2.5
    public var slippageTicks: Int = 1
    public var calibratedFrom: String? = nil
    public init() {}
    public static func defaults(_ s: Symbol) -> EngineConfig {
        var c = EngineConfig()
        if s == .NQ { c.absorptionVolumeMultiple = 5; c.stopBufferATR = 0.3; c.slippageTicks = 2 }
        return c
    }
}

public struct SessionDef: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var nameAr: String
    public var tz: String
    public var startMin: Int
    public var endMin: Int
    public init(id: String, nameAr: String, tz: String, startMin: Int, endMin: Int) {
        self.id = id; self.nameAr = nameAr; self.tz = tz; self.startMin = startMin; self.endMin = endMin
    }
    /// Local exchange hours in each city, so US, UK and Japanese clock changes are handled by the time zone database.
    public static let defaults: [SessionDef] = [
        .init(id: "asia", nameAr: "آسيا", tz: "Asia/Tokyo", startMin: 9 * 60, endMin: 15 * 60 + 30),
        .init(id: "london", nameAr: "لندن", tz: "Europe/London", startMin: 8 * 60, endMin: 16 * 60 + 30),
        .init(id: "newyork", nameAr: "نيويورك", tz: "America/New_York", startMin: 8 * 60, endMin: 17 * 60),
    ]
    public static let fullDay = SessionDef(id: "day", nameAr: "اليوم الكامل", tz: "America/Chicago", startMin: 17 * 60, endMin: 16 * 60)
}
