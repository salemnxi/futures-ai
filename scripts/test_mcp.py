"""Checks the MCP server over stdio: python3 -I scripts/test_mcp.py <futures-mcp> (FUTURES_HOME = folder with state.json)"""
import json, subprocess, sys
msgs = [("initialize", {"protocolVersion": "2025-06-18"}), ("tools/list", {})] + [("tools/call", {"name": n, "arguments": a}) for n, a in
        [("get_market_state", {"symbol": "GC"}), ("get_liquidity", {}), ("get_sessions", {}), ("get_scenarios", {}), ("get_scenario_history", {}), ("get_backtest_results", {}), ("get_provenance", {"symbol": "NQ"}), ("place_order", {})]]
inp = "".join(json.dumps({"jsonrpc": "2.0", "id": i, "method": m, "params": p}) + "\n" for i, (m, p) in enumerate(msgs)) + "not json\n"
r = subprocess.run([sys.argv[1]], input=inp, capture_output=True, text=True, timeout=30)
out = [json.loads(l) for l in r.stdout.splitlines()]
assert len(out) == len(msgs) + 1 and out[0]["result"]["protocolVersion"] == "2025-06-18"
tools = out[1]["result"]["tools"]; assert len(tools) == 7 and all(t["annotations"]["readOnlyHint"] for t in tools)
gc = json.loads(out[2]["result"]["content"][0]["text"]); assert [m["symbol"] for m in gc["markets"]] == ["GC"]
if gc["mode"] == "free_reference":  # reference quotes stay apart from the contract, which has no price here
    assert gc["markets"][0]["price"] is None and gc["free_reference_quotes"][0]["price"] > 0 and gc["upcoming_events"]
else: assert gc["mode"] == "simulated" and gc["markets"][0]["price"] > 0
assert not any(o["result"]["isError"] for o in out[2:9]) and out[9]["result"]["isError"] and out[10]["error"]["code"] == -32700
print("MCP ok;", len(tools), "read-only tools; stale flag:", gc["stale"])
