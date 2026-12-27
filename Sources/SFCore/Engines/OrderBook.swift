import Foundation

/// Limit order book in integer ticks. Built from individual orders (MBO) or from price levels (MBP).
public final class OrderBook {
    public struct Order { public var side: Side; public var price: Int; public var size: Int }
    public struct Level: Equatable { public var size: Int; public var orders: Int }

    public private(set) var orders: [UInt64: Order] = [:]
    public private(set) var bids: [Int: Level] = [:]
    public private(set) var asks: [Int: Level] = [:]
    public private(set) var bestBid: Int?
    public private(set) var bestAsk: Int?
    /// Messages that referred to an order the book does not know. A rising count means lost data.
    public private(set) var orphanCount = 0

    public init() {}
    public var isEmpty: Bool { bids.isEmpty || asks.isEmpty }
    public var isCrossed: Bool { if let b = bestBid, let a = bestAsk { return b >= a }; return false }

    public func clear() {
        orders.removeAll(keepingCapacity: true); bids.removeAll(keepingCapacity: true); asks.removeAll(keepingCapacity: true)
        bestBid = nil; bestAsk = nil; orphanCount = 0
    }

    public func apply(_ action: OrderAction, id: UInt64, side: Side, price: Int, size: Int) {
        switch action {
        case .add:
            if let old = orders[id] { change(old.side, old.price, -old.size, -1) }
            guard size > 0 else { orders[id] = nil; return }
            orders[id] = Order(side: side, price: price, size: size)
            change(side, price, size, 1)
        case .modify:
            guard let old = orders[id] else { orphanCount += 1; return apply(.add, id: id, side: side, price: price, size: size) }
            change(old.side, old.price, -old.size, -1)
            guard size > 0 else { orders[id] = nil; return }
            orders[id] = Order(side: old.side, price: price, size: size)
            change(old.side, price, size, 1)
        case .cancel:
            guard var old = orders[id] else { orphanCount += 1; return }
            // `size` is the cancelled quantity; a partial cancel leaves the rest in place.
            let removed = min(size, old.size)
            old.size -= removed
            if old.size == 0 { orders[id] = nil; change(old.side, old.price, -removed, -1) }
            else { orders[id] = old; change(old.side, old.price, -removed, 0) }
        }
    }

    /// Absolute size for a price level (MBP sources).
    public func set(_ side: Side, price: Int, size: Int) {
        let old = (side == .bid ? bids[price] : asks[price]) ?? Level(size: 0, orders: 0)
        change(side, price, size - old.size, 0)
    }

    public func level(_ side: Side, _ price: Int) -> Level? { side == .bid ? bids[price] : asks[price] }

    private func change(_ side: Side, _ price: Int, _ dSize: Int, _ dOrders: Int) {
        if side == .bid {
            var l = bids[price] ?? Level(size: 0, orders: 0)
            l.size += dSize; l.orders += dOrders
            if l.size <= 0 {
                bids[price] = nil
                if bestBid == price { bestBid = next(bids, from: price, step: -1) }
            } else {
                bids[price] = l
                if bestBid == nil || price > bestBid! { bestBid = price }
            }
        } else {
            var l = asks[price] ?? Level(size: 0, orders: 0)
            l.size += dSize; l.orders += dOrders
            if l.size <= 0 {
                asks[price] = nil
                if bestAsk == price { bestAsk = next(asks, from: price, step: 1) }
            } else {
                asks[price] = l
                if bestAsk == nil || price < bestAsk! { bestAsk = price }
            }
        }
    }

    private func next(_ levels: [Int: Level], from price: Int, step: Int) -> Int? {
        if levels.isEmpty { return nil }
        var p = price
        for _ in 0..<64 { p += step; if levels[p] != nil { return p } }
        return step < 0 ? levels.keys.max() : levels.keys.min()
    }
}
