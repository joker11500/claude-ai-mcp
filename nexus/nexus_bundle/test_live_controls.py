"""NEXUS live control test (DEMO accounts only).

A. Dashboard close button: sends the same WebSocket command the "ปิดออเดอร์" button
   sends (close_module, STAGE 01) to the RUNNING bridge, and checks the test position closes.
   Skipped if any other position is open on the gold symbol, because that button closes
   every position on the symbol.
B. AUTO-CUT: runs the bridge's circuit-breaker logic with a simulated 3% drawdown against
   a 2% cap, with closing limited to this test's own positions (magic 990002) so other
   EAs on the account are never touched.

Start START_NEXUS_FACTORY.bat first. Each test trade is the minimum lot on gold.
"""
import asyncio
import json
import os
import sys
import time

# Windows consoles/pipes may use a legacy codepage (e.g. cp874 on Thai Windows): never crash on print
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(errors="replace")
    except Exception:
        pass

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import MetaTrader5 as mt5  # noqa: E402
import websockets  # noqa: E402
import mt5_factory_bridge as bridge  # noqa: E402

MAGIC = 990002
results = {}


def check(name, ok, detail=""):
    results[name] = bool(ok)
    print(f"  [{'PASS' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))


def mine(sym):
    return [p for p in (mt5.positions_get(symbol=sym) or []) if p.magic == MAGIC]


def others(sym):
    return [p for p in (mt5.positions_get(symbol=sym) or []) if p.magic != MAGIC]


def open_test(sym):
    info, tick = mt5.symbol_info(sym), mt5.symbol_info_tick(sym)
    req = {
        "action": mt5.TRADE_ACTION_DEAL, "symbol": sym, "volume": info.volume_min,
        "type": mt5.ORDER_TYPE_BUY, "price": tick.ask, "deviation": 30, "magic": MAGIC,
        "comment": "NEXUS_CTRLTEST", "type_time": mt5.ORDER_TIME_GTC,
        "type_filling": bridge.get_filling_mode(info),
    }
    res = mt5.order_send(req)
    ok = bool(res and res.retcode == mt5.TRADE_RETCODE_DONE)
    check("Open test BUY", ok, f"ticket {res.order}" if ok else f"retcode {res.retcode if res else mt5.last_error()}")
    time.sleep(1)
    return ok


async def press_close_button(timeout=10):
    url = f"ws://localhost:{bridge.WS_PORT}"
    async with websockets.connect(url, origin=f"http://localhost:{bridge.HTTP_PORT}") as ws:
        await ws.recv()
        await ws.send(json.dumps({"action": "close_module", "index": 0}))
        end = time.time() + timeout
        while time.time() < end:
            d = json.loads(await asyncio.wait_for(ws.recv(), timeout))
            if "MT5 Close" in (d.get("log") or ""):
                return d["log"]
    return None


print("=" * 62)
print("  NEXUS LIVE CONTROL TEST (DEMO)")
print("=" * 62)
if not mt5.initialize():
    print("  MT5 not reachable:", mt5.last_error()); sys.exit(1)
acct = mt5.account_info()
if acct.trade_mode != mt5.ACCOUNT_TRADE_MODE_DEMO:
    print("  Not a DEMO account - stopping without trading."); sys.exit(1)
print(f"  Account #{acct.login} {acct.server} (DEMO)")
bridge.STATE["last_mt5_retry"] = 0
bridge.ensure_mt5()
gold = bridge.STATE["modules"][0]["resolved"]

print("\n[A] Dashboard close button -> running bridge")
if others(gold):
    print(f"  Skipped: {len(others(gold))} other position(s) open on {gold}; the button would close them too.")
elif open_test(gold):
    try:
        log = asyncio.run(press_close_button())
    except Exception as e:  # bridge not running, etc.
        log = None
        print("  Bridge error:", type(e).__name__, e)
    check("Bridge answered close command", log is not None, log or "no reply - is START_NEXUS_FACTORY.bat running?")
    time.sleep(1)
    check("Test position closed", not mine(gold))

print("\n[B] AUTO-CUT circuit breaker (simulated 3% drawdown, cap 2%)")
if open_test(gold):
    real_close = bridge.close_positions
    bridge.close_positions = lambda symbol_filter=None, only_other=False, magic_filter=None: real_close(None, False, MAGIC)
    bridge.STATE["modules"][3]["risk"] = 2.0
    bridge.STATE["auto_cut"] = True
    for m in bridge.STATE["modules"]:
        m["active"] = True
    eq = mt5.account_info().equity
    bridge.STATE["peak_equity"] = eq / (1 - 0.03)
    payload = bridge.build_payload("test")
    bridge.close_positions = real_close
    check("Breaker triggered", "AUTO CIRCUIT BREAKER" in (payload.get("log") or ""), payload.get("log", ""))
    check("AUTO-CUT disarmed after firing", payload.get("auto_cut") is False)
    check("All stages paused", all(not m["active"] for m in payload.get("modules", [])))
    time.sleep(1)
    check("Test position closed", not mine(gold))

left = mine(gold)
if left:
    print(f"\n  !! {len(left)} test position(s) still open - close by hand (comment NEXUS_CTRLTEST)")
print("\n" + "=" * 62)
print(f"  SUMMARY: {sum(results.values())}/{len(results)} checks passed")
print("=" * 62)
mt5.shutdown()
sys.exit(0 if results and all(results.values()) else 1)
