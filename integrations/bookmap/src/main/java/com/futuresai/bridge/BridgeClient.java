package com.futuresai.bridge;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;

/**
 * Sends market data to Futures AI on 127.0.0.1. One way only: messages from the server are ignored.
 * Uses the JDK alone, so it can be tested without Bookmap.
 */
public final class BridgeClient implements AutoCloseable {
    private static final int MAX_QUEUE = 200_000, MAX_BATCH = 2_000;
    private final LinkedBlockingQueue<String> queue = new LinkedBlockingQueue<>(MAX_QUEUE);
    private final URI uri;
    private final Path tokenFile;
    private final String helloTail;
    private final Supplier<List<String>> snapshot;
    private final Thread worker;
    private volatile boolean running = true, resync = true;

    /** @param snapshot current book as "o" or "d" events; called on the worker thread after every (re)connect */
    public BridgeClient(int port, Path tokenFile, String source, String symbol, String contract, double tick, boolean delayed, boolean mbo, Supplier<List<String>> snapshot) {
        this.uri = URI.create("ws://127.0.0.1:" + port + "/");
        this.tokenFile = tokenFile;
        this.snapshot = snapshot;
        this.helloTail = "\"source\":" + quote(source) + ",\"symbol\":" + quote(symbol) + ",\"contract\":" + quote(contract)
                + ",\"tick\":" + tick + ",\"delayed\":" + delayed + ",\"mbo\":" + mbo + "}";
        this.worker = new Thread(this::run, "futures-bridge");
        this.worker.setDaemon(true);
    }
    public void start() { worker.start(); }

    /** Never blocks the platform. If the queue is full the connection restarts with a new snapshot, so no gap stays hidden. */
    public void send(String event) { if (!queue.offer(event)) resync = true; }

    static String quote(String s) {
        StringBuilder b = new StringBuilder("\"");
        for (char c : s.toCharArray()) { if (c == '"' || c == '\\') b.append('\\').append(c); else if (c < 32) b.append(' '); else b.append(c); }
        return b.append('"').toString();
    }
    private void run() {
        HttpClient http = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build();
        long wait = 1;
        while (running) {
            WebSocket ws = null;
            try {
                String token = Files.readString(tokenFile).trim();
                Listener l = new Listener();
                ws = http.newWebSocketBuilder().connectTimeout(Duration.ofSeconds(3)).buildAsync(uri, l).get(5, TimeUnit.SECONDS);
                text(ws, "{\"type\":\"hello\",\"token\":" + quote(token) + "," + helloTail);
                long seq = 0;
                resync = false;
                // Events queued before the snapshot are already part of it.
                queue.clear();
                List<String> first = new ArrayList<>(snapshot.get());
                first.add("[\"s\"," + nowNs() + "]");
                for (int i = 0; i < first.size(); i += MAX_BATCH) text(ws, batch(seq++, first.subList(i, Math.min(first.size(), i + MAX_BATCH))));
                wait = 1;
                List<String> out = new ArrayList<>(MAX_BATCH);
                while (running && !resync && !l.closed) {
                    String e = queue.poll(1, TimeUnit.SECONDS);
                    if (e == null) continue;
                    out.add(e);
                    Thread.sleep(20); // groups events; adds at most 20 ms
                    queue.drainTo(out, MAX_BATCH - 1);
                    text(ws, batch(seq++, out));
                    out.clear();
                }
            } catch (InterruptedException e) {
                break;
            } catch (Exception e) {
                // App closed or token missing: try again later. Nothing is logged that could hold the token.
            } finally {
                if (ws != null) ws.abort();
            }
            try { Thread.sleep(wait * 1000); } catch (InterruptedException e) { break; }
            wait = Math.min(30, wait * 2);
        }
    }
    static String batch(long seq, List<String> ev) { return "{\"type\":\"batch\",\"seq\":" + seq + ",\"events\":[" + String.join(",", ev) + "]}"; }
    private static void text(WebSocket ws, String s) throws Exception { ws.sendText(s, true).get(5, TimeUnit.SECONDS); }
    public static long nowNs() { return System.currentTimeMillis() * 1_000_000L; }

    @Override public void close() { running = false; worker.interrupt(); }

    private static final class Listener implements WebSocket.Listener {
        volatile boolean closed;
        @Override public CompletionStage<?> onClose(WebSocket w, int code, String reason) { closed = true; return null; }
        @Override public void onError(WebSocket w, Throwable t) { closed = true; }
    }
}
