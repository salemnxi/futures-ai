using System.Collections.Concurrent;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;

namespace FuturesAI;

/// <summary>Sends market data to Futures AI on 127.0.0.1. One way only. No ATAS types, so it can be tested alone.</summary>
public sealed class BridgeClient : IDisposable
{
    private const int MaxQueue = 200_000, MaxBatch = 2_000;
    private readonly ConcurrentQueue<string> _queue = new();
    private readonly CancellationTokenSource _stop = new();
    private readonly Func<List<string>> _snapshot;
    private readonly Uri _uri;
    private readonly string _tokenFile, _helloTail;
    private volatile bool _resync;

    public BridgeClient(int port, string tokenFile, string source, string symbol, string contract, decimal tick, bool delayed, bool mbo, Func<List<string>> snapshot)
    {
        _uri = new Uri($"ws://127.0.0.1:{port}/"); _tokenFile = tokenFile; _snapshot = snapshot;
        _helloTail = $"\"source\":{Q(source)},\"symbol\":{Q(symbol)},\"contract\":{Q(contract)},\"tick\":{N(tick)},\"delayed\":{B(delayed)},\"mbo\":{B(mbo)}}}";
    }
    public void Start() => Task.Run(RunAsync);

    /// <summary>Never blocks the platform. A full queue restarts the link with a new snapshot, so no gap stays hidden.</summary>
    public void Send(string e) { if (_queue.Count >= MaxQueue) _resync = true; else _queue.Enqueue(e); }

    public static string Q(string s) => JsonSerializer.Serialize(s);
    public static string N(decimal d) => d.ToString(System.Globalization.CultureInfo.InvariantCulture);
    private static string B(bool b) => b ? "true" : "false";
    public static long Ns(DateTime utc) => (utc - DateTime.UnixEpoch).Ticks * 100;

    private async Task RunAsync()
    {
        var wait = 1;
        while (!_stop.IsCancellationRequested)
        {
            using var ws = new ClientWebSocket();
            try
            {
                var token = (await File.ReadAllTextAsync(_tokenFile, _stop.Token)).Trim();
                await ws.ConnectAsync(_uri, _stop.Token);
                await Text(ws, $"{{\"type\":\"hello\",\"token\":{Q(token)},{_helloTail}");
                long seq = 0;
                _resync = false;
                _queue.Clear(); // these events are already part of the snapshot
                var first = _snapshot();
                first.Add($"[\"s\",{Ns(DateTime.UtcNow)}]");
                foreach (var part in first.Chunk(MaxBatch)) await Text(ws, Batch(seq++, part));
                wait = 1;
                var closed = ws.ReceiveAsync(new byte[256], _stop.Token); // completes only when the app closes the link
                var batch = new List<string>(MaxBatch);
                while (!_resync && !closed.IsCompleted)
                {
                    await Task.Delay(20, _stop.Token);
                    while (batch.Count < MaxBatch && _queue.TryDequeue(out var e)) batch.Add(e);
                    if (batch.Count == 0) continue;
                    await Text(ws, Batch(seq++, batch));
                    batch.Clear();
                }
            }
            catch (OperationCanceledException) when (_stop.IsCancellationRequested) { return; }
            catch (Exception) { /* App closed or token missing: try again later. */ }
            try { await Task.Delay(wait * 1000, _stop.Token); } catch (OperationCanceledException) { return; }
            wait = Math.Min(30, wait * 2);
        }
    }
    private static string Batch(long seq, IEnumerable<string> ev) => $"{{\"type\":\"batch\",\"seq\":{seq},\"events\":[{string.Join(",", ev)}]}}";
    private Task Text(ClientWebSocket ws, string s) => ws.SendAsync(Encoding.UTF8.GetBytes(s), WebSocketMessageType.Text, true, _stop.Token);
    public void Dispose() => _stop.Cancel();
}
