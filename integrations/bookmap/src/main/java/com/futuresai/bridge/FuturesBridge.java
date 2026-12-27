package com.futuresai.bridge;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

import velox.api.layer1.annotations.Layer1ApiVersion;
import velox.api.layer1.annotations.Layer1ApiVersionValue;
import velox.api.layer1.annotations.Layer1SimpleAttachable;
import velox.api.layer1.annotations.Layer1StrategyName;
import velox.api.layer1.data.InstrumentInfo;
import velox.api.layer1.data.TradeInfo;
import velox.api.layer1.simplified.Api;
import velox.api.layer1.simplified.CustomModule;
import velox.api.layer1.simplified.InitialState;
import velox.api.layer1.simplified.MarketByOrderDepthDataListener;
import velox.api.layer1.simplified.TimeListener;
import velox.api.layer1.simplified.TradeDataListener;

/** Read-only add-on: forwards order-by-order depth and trades of GC and NQ. It never calls an order function. */
@Layer1SimpleAttachable
@Layer1StrategyName("Futures AI Bridge")
@Layer1ApiVersion(Layer1ApiVersionValue.VERSION2)
public class FuturesBridge implements CustomModule, TradeDataListener, MarketByOrderDepthDataListener, TimeListener {
    private static final int PORT = Integer.getInteger("futures.bridge.port", 47831);
    private record Order(boolean bid, int price, int size) {}

    private final Map<String, Order> book = new HashMap<>();
    private BridgeClient client;
    private double pips;
    private long time;

    @Override public void initialize(String alias, InstrumentInfo info, Api api, InitialState state) {
        String symbol = symbolOf(alias);
        if (symbol == null) return;
        pips = info.pips;
        String roaming = System.getenv("APPDATA"); // set on Windows only
        Path data = roaming != null ? Path.of(roaming) : Path.of(System.getProperty("user.home"), "Library", "Application Support");
        Path token = data.resolve("FuturesAI").resolve("bridge-token");
        // Delayed feeds must be declared: set -Dfutures.bridge.delayed=true. The app also measures the delay itself.
        client = new BridgeClient(PORT, token, "Bookmap", symbol, alias, pips, Boolean.getBoolean("futures.bridge.delayed"), true, this::snapshot);
        client.start();
    }
    /** GC or NQ futures only. Micro contracts (MGC, MNQ) are different products and are refused. */
    static String symbolOf(String alias) {
        String a = alias.toUpperCase();
        if (a.matches("^GC[FGHJKMNQUVXZ]\\d.*")) return "GC";
        if (a.matches("^NQ[HMUZ]\\d.*")) return "NQ";
        return null;
    }
    private long ts() { return time > 0 ? time : BridgeClient.nowNs(); }
    private String price(int level) { return Double.toString(Math.round(level * pips * 1e6) / 1e6); }
    private String order(String act, String id, Order o, int size) {
        return "[\"o\"," + ts() + ",\"" + act + "\"," + BridgeClient.quote(id) + ",\"" + (o.bid ? "B" : "A") + "\"," + price(o.price) + "," + size + "]";
    }
    private synchronized List<String> snapshot() {
        List<String> out = new ArrayList<>(book.size() + 1);
        out.add("[\"r\"," + ts() + "]");
        book.forEach((id, o) -> out.add(order("A", id, o, o.size)));
        return out;
    }
    @Override public synchronized void send(String orderId, boolean isBid, int price, int size) {
        Order o = new Order(isBid, price, size);
        book.put(orderId, o);
        if (client != null) client.send(order("A", orderId, o, size));
    }
    @Override public synchronized void replace(String orderId, int price, int size) {
        Order old = book.get(orderId);
        if (old == null) return;
        Order o = new Order(old.bid, price, size);
        book.put(orderId, o);
        if (client != null) client.send(order("M", orderId, o, size));
    }
    @Override public synchronized void cancel(String orderId) {
        Order o = book.remove(orderId);
        if (o != null && client != null) client.send(order("C", orderId, o, o.size));
    }
    @Override public synchronized void onTrade(double price, int size, TradeInfo t) {
        if (client == null || size <= 0) return;
        client.send("[\"t\"," + ts() + "," + price((int) Math.round(price)) + "," + size + ",\"" + (t.isBidAggressor ? "B" : "S") + "\"]");
    }
    @Override public void onTimestamp(long t) { time = t; }
    @Override public void stop() { if (client != null) client.close(); }
}
