"""NEXUS self-test: checks the MT5 demo connection and the dashboard bridge end to end.

Steps 1-5 only read data. Step 6 (optional, you type 'y') opens the smallest
possible BUY on the gold symbol and closes it again through the bridge's own
close code. It refuses to trade on anything that is not a DEMO account.
A copy of everything printed is saved to test_report.txt.
"""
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
REPORT = os.path.join(HERE, "test_report.txt")
TEST_MAGIC = 990001
_lines = []
results = {}


def say(msg=""):
    print(msg)
    _lines.append(str(msg))


def result(name, ok, detail=""):
    results[name] = ok
    say(f"  [{'PASS' if ok else 'FAIL'}] {name}" + (f" - {detail}" if detail else ""))


def save_report():
    with open(REPORT, "w", encoding="utf-8") as f:
        f.write("\n".join(_lines) + "\n")


def finish(code):
    say()
    say("=" * 62)
    passed = sum(1 for v in results.values() if v)
    say(f"  SUMMARY: {passed}/{len(results)} checks passed")
    say(f"  Report saved to: {REPORT}")
    say("=" * 62)
    save_report()
    sys.exit(code)


say("=" * 62)
say("  NEXUS SMART FACTORY // MT5 DEMO SELF-TEST")
say("=" * 62)

# 1. Libraries
say("\n[1] Python libraries")
try:
    import MetaTrader5 as mt5
    result("MetaTrader5 package", True, f"version {getattr(mt5, '__version__', '?')}")
except ImportError:
    result("MetaTrader5 package", False, "run: python -m pip install MetaTrader5")
    finish(1)
try:
    import websockets  # noqa: F401
    result("websockets package", True)
except ImportError:
    result("websockets package", False, "run: python -m pip install websockets")
    finish(1)

import mt5_factory_bridge as bridge  # noqa: E402

# 2. Terminal + account
say("\n[2] MT5 terminal and account")
if not mt5.initialize():
    result("Connect to MT5 terminal", False,
           f"{mt5.last_error()} - open MetaTrader 5 and log in to your demo account first")
    finish(1)
result("Connect to MT5 terminal", True)

acct = mt5.account_info()
term = mt5.terminal_info()
if acct is None:
    result("Read account", False, str(mt5.last_error()))
    finish(1)
is_demo = acct.trade_mode == mt5.ACCOUNT_TRADE_MODE_DEMO
mode_name = {mt5.ACCOUNT_TRADE_MODE_DEMO: "DEMO", mt5.ACCOUNT_TRADE_MODE_CONTEST: "CONTEST",
             mt5.ACCOUNT_TRADE_MODE_REAL: "REAL"}.get(acct.trade_mode, str(acct.trade_mode))
say(f"  Account #{acct.login} | {acct.server} | {mode_name} | {acct.currency}")
say(f"  Balance {acct.balance:,.2f} | Equity {acct.equity:,.2f} | Leverage 1:{acct.leverage}")
result("Account is DEMO", is_demo, "" if is_demo else f"this is a {mode_name} account - trade test will be skipped")
algo_on = bool(term and term.trade_allowed)
result("Algo Trading button ON", algo_on, "" if algo_on else "press the 'Algo Trading' button in MT5 (needed for closing orders)")
result("Account allows trading", bool(acct.trade_allowed))

# 3. Symbols
say("\n[3] Broker symbols")
bridge.STATE["last_mt5_retry"] = 0
bridge.ensure_mt5()
for mod in bridge.STATE["modules"][:3]:
    sym = mod["resolved"]
    tick = mt5.symbol_info_tick(sym)
    info = mt5.symbol_info(sym)
    if tick and info and tick.bid > 0:
        result(f"{mod['base']} -> {sym}", True,
               f"bid {tick.bid} ask {tick.ask} spread {info.spread} pts, min lot {info.volume_min}")
    else:
        result(f"{mod['base']} -> {sym}", False, "symbol not found or no price (market closed?)")

# 4. Dashboard data (exactly what the web page receives)
say("\n[4] Dashboard payload")
payload = bridge.build_payload("http://test:8080")
ok = payload.get("mt5_connected") is True
result("Bridge builds live payload", ok)
if ok:
    a = payload["account"]
    say(f"  Equity {a['equity']:,.2f} | DD {a['drawdown_pct']}% | margin level {a['margin_level']}")
    for i, m in enumerate(payload["modules"]):
        say(f"  STAGE 0{i+1} {m['symbol']:<10} price {m['price']:<12} orders {m['orders']} P&L {m['net_pnl']:+.2f}")
    json.dumps(payload)
    result("Payload is valid JSON", True)

# 5. Existing positions (read only)
say("\n[5] Open positions")
positions = mt5.positions_get() or []
say(f"  {len(positions)} open position(s) on this account")

# 6. Optional live trade test (demo only)
say("\n[6] Open + close test trade")
if not is_demo:
    say("  Skipped: not a demo account.")
    finish(0 if all(results.values()) else 1)
if not algo_on:
    say("  Skipped: turn on Algo Trading in MT5 and run again.")
    finish(1)

gold = bridge.STATE["modules"][0]["resolved"]
info = mt5.symbol_info(gold)
if info is None:
    say(f"  Skipped: {gold} not available.")
    finish(1)
vol = info.volume_min
answer = input(f"  Open BUY {vol} lot {gold} on DEMO and close it right away? (y/n): ").strip().lower()
_lines.append(f"  > {answer}")
if answer != "y":
    say("  Skipped by user.")
    finish(0 if all(results.values()) else 1)

tick = mt5.symbol_info_tick(gold)
req = {
    "action": mt5.TRADE_ACTION_DEAL,
    "symbol": gold,
    "volume": vol,
    "type": mt5.ORDER_TYPE_BUY,
    "price": tick.ask,
    "deviation": 30,
    "magic": TEST_MAGIC,
    "comment": "NEXUS_SELFTEST",
    "type_time": mt5.ORDER_TIME_GTC,
    "type_filling": bridge.get_filling_mode(info),
}
res = mt5.order_send(req)
if not res or res.retcode != mt5.TRADE_RETCODE_DONE:
    code = res.retcode if res else mt5.last_error()
    comment = res.comment if res else ""
    result("Open test BUY", False, f"retcode {code} {comment} (10018 = market closed, 10027 = Algo Trading off)")
    finish(1)
result("Open test BUY", True, f"ticket {res.order} at {res.price}")

time.sleep(2)
mine = [p for p in (mt5.positions_get(symbol=gold) or []) if p.magic == TEST_MAGIC]
result("Position visible to bridge", len(mine) > 0, f"{len(mine)} test position(s)")
p2 = bridge.build_payload("http://test:8080")
result("Dashboard counts the order", p2["modules"][0]["orders"] >= 1, f"STAGE 01 orders = {p2['modules'][0]['orders']}")

closed, failed = bridge.close_positions(gold, magic_filter=TEST_MAGIC)
result("Close via bridge code", closed >= 1 and failed == 0, f"closed {closed}, failed {failed}")
time.sleep(1)
left = [p for p in (mt5.positions_get(symbol=gold) or []) if p.magic == TEST_MAGIC]
result("No test position left", len(left) == 0)
if left:
    say("  !! A test position is still open - close it by hand in MT5 (comment NEXUS_SELFTEST)")

finish(0 if all(results.values()) else 1)
