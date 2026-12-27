using System.ComponentModel;
using ATAS.DataFeedsCore;
using ATAS.Indicators;

namespace FuturesAI;

/// <summary>Read-only indicator: forwards order-by-order depth and trades of GC and NQ. It never calls a trading function.</summary>
[DisplayName("Futures AI Bridge")]
public class FuturesBridge : Indicator
{
    private readonly object _lock = new();
    private readonly Dictionary<long, (char Side, decimal Price, decimal Size)> _book = new();
    private BridgeClient? _client;
    private bool _started;

    [DisplayName("Port")] public int Port { get; set; } = 47831;
    [DisplayName("Delayed data")] public bool Delayed { get; set; }

    protected override void OnCalculate(int bar, decimal value)
    {
        if (_started || InstrumentInfo is null) return;
        _started = true;
        var name = InstrumentInfo.Instrument.ToUpperInvariant();
        // Micro contracts (MGC, MNQ) are different products and are refused.
        var symbol = name.StartsWith("GC") ? "GC" : name.StartsWith("NQ") ? "NQ" : null;
        if (symbol is null) return;
        var data = OperatingSystem.IsWindows() ? Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData)
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support");
        var token = Path.Combine(data, "FuturesAI", "bridge-token");
        _client = new BridgeClient(Port, token, "ATAS", symbol, InstrumentInfo.Instrument, InstrumentInfo.TickSize, Delayed, true, Snapshot);
        _ = StartAsync();
    }
    private async Task StartAsync()
    {
        await SubscribeMarketByOrderData();
        lock (_lock) foreach (var o in MarketByOrders) Keep(o);
        _client?.Start();
    }
    private static char Side(MarketByOrder o) => o.Side == MarketDataType.Bid ? 'B' : 'A';
    private void Keep(MarketByOrder o) => _book[o.ExchangeOrderId] = (Side(o), o.Price, o.Volume);
    private static string Order(long ts, char act, long id, char side, decimal price, decimal size) =>
        $"[\"o\",{ts},\"{act}\",\"{id}\",\"{side}\",{BridgeClient.N(price)},{BridgeClient.N(size)}]";

    private List<string> Snapshot()
    {
        var ts = BridgeClient.Ns(DateTime.UtcNow);
        lock (_lock)
        {
            var o = new List<string>(_book.Count + 2) { $"[\"r\",{ts}]" };
            foreach (var (id, x) in _book) o.Add(Order(ts, 'A', id, x.Side, x.Price, x.Size));
            return o;
        }
    }
    protected override void OnMarketByOrdersChanged(IEnumerable<MarketByOrder> values)
    {
        lock (_lock)
            foreach (var o in values)
            {
                var ts = BridgeClient.Ns(o.Time.ToUniversalTime());
                switch (o.Type)
                {
                    case MarketByOrderUpdateTypes.Snapshot:
                    case MarketByOrderUpdateTypes.New: Keep(o); _client?.Send(Order(ts, 'A', o.ExchangeOrderId, Side(o), o.Price, o.Volume)); break;
                    case MarketByOrderUpdateTypes.Change: Keep(o); _client?.Send(Order(ts, 'M', o.ExchangeOrderId, Side(o), o.Price, o.Volume)); break;
                    case MarketByOrderUpdateTypes.Delete:
                        if (_book.Remove(o.ExchangeOrderId, out var old)) _client?.Send(Order(ts, 'C', o.ExchangeOrderId, old.Side, old.Price, old.Size));
                        break;
                }
            }
    }
    protected override void OnNewTrade(MarketDataArg t)
    {
        var a = t.Direction == TradeDirection.Buy ? "B" : t.Direction == TradeDirection.Sell ? "S" : "N";
        _client?.Send($"[\"t\",{BridgeClient.Ns(t.Time.ToUniversalTime())},{BridgeClient.N(t.Price)},{BridgeClient.N(t.Volume)},\"{a}\"]");
    }
    protected override void OnDispose() { _client?.Dispose(); base.OnDispose(); }
}
