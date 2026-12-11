import asyncio
import json
import os
import socket
import sys
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

# Windows consoles/pipes may use a legacy codepage (e.g. cp874 on Thai Windows): never crash on print
for _s in (sys.stdout, sys.stderr):
    try:
        _s.reconfigure(errors="replace")
    except Exception:
        pass

try:
    import MetaTrader5 as mt5
except ImportError:
    mt5 = None

import websockets

HTTP_PORT = 8080
WS_PORT = 18765  # uncommon port: 8765 is often taken by other local tools
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
# Only these files are served over HTTP (the bridge source is NOT exposed on the LAN)
SERVED_FILES = {"/nexus_smart_factory.html"}

# Global control state shared across all connected PC & Mobile dashboards
STATE = {
    "auto_cut": False,
    "modules": [
        {"base": "XAUUSD", "aliases": ["XAUUSD", "XAUUSDm", "XAUUSDc", "XAUUSD.a", "GOLD", "GOLDm"], "resolved": "XAUUSD", "active": True, "risk": 1.5},
        {"base": "BTCUSD", "aliases": ["BTCUSD", "BTCUSDm", "BTCUSDc", "BTCUSDT", "BITCOIN"], "resolved": "BTCUSD", "active": True, "risk": 2.0},
        {"base": "EURUSD", "aliases": ["EURUSD", "EURUSDm", "EURUSDc", "EURUSD.a"], "resolved": "EURUSD", "active": True, "risk": 1.0},
        {"base": "EQUITY", "aliases": [], "resolved": "EQUITY", "active": True, "risk": 10.0},
    ],
    "peak_equity": 0.0,
    "last_mt5_retry": 0.0,
    "mt5_ready": False,
}

RISK_LIMITS = [(0.5, 10.0), (0.5, 10.0), (0.5, 10.0), (2.0, 30.0)]

CLIENTS = set()


def get_lan_ip() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


class QuietHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=BASE_DIR, **kwargs)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in ("/", "/index.html"):
            path = "/nexus_smart_factory.html"
        if path not in SERVED_FILES:
            self.send_error(404)
            return
        self.path = path
        return super().do_GET()

    def do_HEAD(self):
        self.do_GET()

    def log_message(self, format, *args):
        pass


def port_in_use(port: int) -> bool:
    # On Windows a program bound to 127.0.0.1:<port> silently takes localhost traffic
    # even if we bind 0.0.0.0:<port>, so check by connecting first.
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.5)
        return s.connect_ex(("127.0.0.1", port)) == 0


def start_http_server():
    server = ThreadingHTTPServer(("0.0.0.0", HTTP_PORT), QuietHandler)
    server.serve_forever()


def resolve_broker_symbols():
    """Auto-detect broker symbol suffixes such as XAUUSDm or BTCUSDm."""
    if not mt5:
        return
    all_syms = mt5.symbols_get()
    if not all_syms:
        return
    names = [s.name for s in all_syms]
    upper_map = {n.upper(): n for n in names}

    for mod in STATE["modules"][:3]:
        found = None
        for alias in mod["aliases"]:
            if alias.upper() in upper_map:
                found = upper_map[alias.upper()]
                break
        if not found:
            for n in names:
                if mod["base"] in n.upper():
                    found = n
                    break
        if found:
            mod["resolved"] = found
            mt5.symbol_select(found, True)


def ensure_mt5() -> bool:
    if mt5 is None:
        return False
    if STATE["mt5_ready"]:
        info = mt5.account_info()
        if info is not None:
            return True
        STATE["mt5_ready"] = False

    now = time.time()
    if now - STATE["last_mt5_retry"] < 4.0:
        return False
    STATE["last_mt5_retry"] = now

    if mt5.initialize():
        info = mt5.account_info()
        if info is not None:
            STATE["mt5_ready"] = True
            STATE["peak_equity"] = max(info.balance, info.equity)
            resolve_broker_symbols()
            print(f"[MT5] Connected: Account #{info.login} | Server: {info.server}")
            return True
    return False


def get_filling_mode(sym_info):
    """Auto-select broker-compatible filling mode for closing orders."""
    fm = getattr(sym_info, "filling_mode", 0)
    if fm & 2:  # SYMBOL_FILLING_IOC
        return mt5.ORDER_FILLING_IOC
    if fm & 1:  # SYMBOL_FILLING_FOK
        return mt5.ORDER_FILLING_FOK
    return mt5.ORDER_FILLING_RETURN


def module_symbols() -> set:
    return {m["resolved"].upper() for m in STATE["modules"][:3]}


def close_positions(symbol_filter=None, only_other=False, magic_filter=None) -> tuple:
    """Close open MT5 positions.

    symbol_filter: close only this symbol.
    only_other:    close only positions whose symbol is NOT one of stage 1-3 symbols.
    magic_filter:  close only positions with this magic number (used by the self-test).
    neither:       close everything.
    """
    if not ensure_mt5():
        return 0, 0
    positions = mt5.positions_get(symbol=symbol_filter) if symbol_filter else mt5.positions_get()
    if not positions:
        return 0, 0
    if only_other:
        known = module_symbols()
        positions = [p for p in positions if p.symbol.upper() not in known]
    if magic_filter is not None:
        positions = [p for p in positions if p.magic == magic_filter]

    closed, failed = 0, 0
    for pos in positions:
        tick = mt5.symbol_info_tick(pos.symbol)
        sym_info = mt5.symbol_info(pos.symbol)
        if not tick or not sym_info:
            failed += 1
            continue

        is_buy = pos.type == mt5.POSITION_TYPE_BUY
        close_type = mt5.ORDER_TYPE_SELL if is_buy else mt5.ORDER_TYPE_BUY
        price = tick.bid if is_buy else tick.ask

        req = {
            "action": mt5.TRADE_ACTION_DEAL,
            "symbol": pos.symbol,
            "volume": pos.volume,
            "type": close_type,
            "position": pos.ticket,
            "price": price,
            "deviation": 30,
            "magic": pos.magic,
            "comment": "NEXUS_FACTORY_CLOSE",
            "type_time": mt5.ORDER_TIME_GTC,
            "type_filling": get_filling_mode(sym_info),
        }
        res = mt5.order_send(req)
        if res and res.retcode == mt5.TRADE_RETCODE_DONE:
            closed += 1
        else:
            failed += 1
            code = res.retcode if res else mt5.last_error()
            print(f"[MT5] Close failed #{pos.ticket} {pos.symbol}: {code}")
    return closed, failed


def build_payload(mobile_url: str, log_msg: str = "") -> dict:
    if not ensure_mt5():
        return {
            "type": "status",
            "mt5_connected": False,
            "mobile_url": mobile_url,
            "log": log_msg,
        }

    acct = mt5.account_info()
    if acct is None:
        STATE["mt5_ready"] = False
        return {"type": "status", "mt5_connected": False, "mobile_url": mobile_url, "log": log_msg}
    positions = mt5.positions_get() or []

    balance = float(acct.balance)
    equity = float(acct.equity)
    STATE["peak_equity"] = max(STATE["peak_equity"], balance, equity)
    ref_base = max(balance, STATE["peak_equity"], 1e-9)
    dd_pct = max(0.0, ((ref_base - equity) / ref_base) * 100.0)

    # Auto Drawdown Circuit Breaker (only when the user armed AUTO-CUT)
    dd_cap = STATE["modules"][3]["risk"]
    if STATE["auto_cut"] and dd_pct >= dd_cap and len(positions) > 0:
        closed, failed = close_positions(None)
        STATE["auto_cut"] = False
        for m in STATE["modules"]:
            m["active"] = False
        log_msg = f"⚡ AUTO CIRCUIT BREAKER TRIGGERED (DD {dd_pct:.2f}% >= {dd_cap:.1f}%): Closed {closed}, Failed {failed}"
        print(f"[NEXUS] AUTO CIRCUIT BREAKER: DD {dd_pct:.2f}% >= {dd_cap:.1f}% | closed {closed} failed {failed}")
        positions = mt5.positions_get() or []

    # Group real positions by module symbol (unknown symbols -> stage 4 "Other")
    known_syms = {m["resolved"].upper(): idx for idx, m in enumerate(STATE["modules"][:3])}
    mod_stats = [{"net_pnl": 0.0, "swap": 0.0, "lots": 0.0, "orders": 0} for _ in range(4)]

    for pos in positions:
        idx = known_syms.get(pos.symbol.upper(), 3)
        swap_val = float(getattr(pos, "swap", 0.0))
        net_val = float(pos.profit) + swap_val
        mod_stats[idx]["net_pnl"] += net_val
        mod_stats[idx]["swap"] += swap_val
        mod_stats[idx]["lots"] += float(pos.volume)
        mod_stats[idx]["orders"] += 1

    modules_out = []
    for idx, mod in enumerate(STATE["modules"]):
        price = 0.0
        spread_str = "--"
        if idx < 3:
            tick = mt5.symbol_info_tick(mod["resolved"])
            sym_info = mt5.symbol_info(mod["resolved"])
            if tick:
                price = float(tick.bid)
            if sym_info:
                spread_str = str(sym_info.spread)
        else:
            price = equity

        modules_out.append({
            "symbol": mod["resolved"],
            "active": mod["active"],
            "risk": mod["risk"],
            "price": price,
            "spread": spread_str,
            "net_pnl": round(mod_stats[idx]["net_pnl"], 2),
            "swap": round(mod_stats[idx]["swap"], 2),
            "lots": round(mod_stats[idx]["lots"], 2),
            "orders": mod_stats[idx]["orders"],
        })

    return {
        "type": "tick",
        "mt5_connected": True,
        "mobile_url": mobile_url,
        "auto_cut": STATE["auto_cut"],
        "account": {
            "login": acct.login,
            "server": acct.server,
            "balance": round(balance, 2),
            "equity": round(equity, 2),
            "margin_level": round(float(acct.margin_level), 1),
            "drawdown_pct": round(dd_pct, 2),
        },
        "modules": modules_out,
        "log": log_msg,
    }


def _index(cmd):
    try:
        return int(cmd.get("index", -1))
    except (TypeError, ValueError):
        return -1


async def handle_command(raw: str, mobile_url: str) -> str:
    try:
        cmd = json.loads(raw)
    except Exception:
        return ""
    if not isinstance(cmd, dict):
        return ""
    action = cmd.get("action")
    idx = _index(cmd)

    if action == "toggle_module" and 0 <= idx < 4:
        STATE["modules"][idx]["active"] = bool(cmd.get("active", True))
        return f"MT5 Bridge: STAGE 0{idx+1} -> {'ACTIVE' if STATE['modules'][idx]['active'] else 'PAUSED'}"

    if action == "toggle_all":
        val = bool(cmd.get("active", True))
        for m in STATE["modules"]:
            m["active"] = val
        return f"MT5 Bridge: ALL MODULES -> {'ACTIVE' if val else 'PAUSED'}"

    if action == "set_risk" and 0 <= idx < 4:
        lo, hi = RISK_LIMITS[idx]
        try:
            val = float(cmd.get("risk", STATE["modules"][idx]["risk"]))
        except (TypeError, ValueError):
            return ""
        STATE["modules"][idx]["risk"] = min(hi, max(lo, val))
        return f"MT5 Bridge: Updated STAGE 0{idx+1} limit to {STATE['modules'][idx]['risk']:.1f}%"

    if action == "set_autocut":
        STATE["auto_cut"] = bool(cmd.get("enabled", False))
        return f"MT5 Bridge: Auto Equity Circuit Breaker -> {'ARMED' if STATE['auto_cut'] else 'OFF'}"

    if action == "close_module" and 0 <= idx < 4:
        if idx == 3:
            # Stage 4 only closes "Other" symbols (not XAU/BTC/EUR) — use EMERGENCY CLOSE ALL for everything
            closed, failed = close_positions(None, only_other=True)
            label = "OTHER SYMBOLS"
        else:
            label = STATE["modules"][idx]["resolved"]
            closed, failed = close_positions(label)
        print(f"[NEXUS] Close {label}: closed {closed} failed {failed}")
        return f"MT5 Close ({label}): Closed {closed} order(s), Failed {failed}"

    if action == "emergency_close_all":
        for m in STATE["modules"]:
            m["active"] = False
        closed, failed = close_positions(None)
        print(f"[NEXUS] EMERGENCY CLOSE ALL: closed {closed} failed {failed}")
        return f"⚡ EMERGENCY CLOSE ALL: Closed {closed} order(s), Failed {failed}"

    if action == "ping":
        return "MT5 Bridge: pong"

    return ""


async def ws_handler(websocket, *args):
    """Compatible with both websockets <14 and >=14."""
    CLIENTS.add(websocket)
    mobile_url = f"http://{get_lan_ip()}:{HTTP_PORT}"
    try:
        await websocket.send(json.dumps(build_payload(mobile_url)))
        async for message in websocket:
            log_msg = await handle_command(message, mobile_url)
            if log_msg:
                payload = json.dumps(build_payload(mobile_url, log_msg))
                await asyncio.gather(*(c.send(payload) for c in list(CLIENTS)), return_exceptions=True)
    except Exception:
        pass
    finally:
        CLIENTS.discard(websocket)


async def broadcast_loop():
    mobile_url = f"http://{get_lan_ip()}:{HTTP_PORT}"
    while True:
        if CLIENTS:
            payload = json.dumps(build_payload(mobile_url))
            await asyncio.gather(*(c.send(payload) for c in list(CLIENTS)), return_exceptions=True)
        await asyncio.sleep(0.75)


def allowed_origins(lan_ip: str) -> list:
    # Only the dashboard served by THIS bridge may send commands.
    # Blocks other websites open in your browser from closing your orders via the WebSocket port
    hosts = {"localhost", "127.0.0.1", lan_ip}
    return [f"http://{h}:{HTTP_PORT}" for h in hosts]


async def main():
    busy = [p for p in (HTTP_PORT, WS_PORT) if port_in_use(p)]
    if busy:
        print("=" * 62)
        print(f"  [ERROR] Port {', '.join(map(str, busy))} is already used by another program")
        print("  (or NEXUS is already running in another window).")
        print("  Close that program, or change HTTP_PORT / WS_PORT at the top of")
        print("  mt5_factory_bridge.py (and the ws port in nexus_smart_factory.html).")
        print("=" * 62)
        return

    lan_ip = get_lan_ip()
    http_thread = threading.Thread(target=start_http_server, daemon=True)
    http_thread.start()

    print("=" * 62)
    print("  NEXUS SMART FACTORY // MT5 REAL-TIME BRIDGE ONLINE")
    print("=" * 62)
    print(f"  [PC Dashboard]     http://localhost:{HTTP_PORT}")
    print(f"  [Mobile Wi-Fi]     http://{lan_ip}:{HTTP_PORT}")
    print(f"  [WebSocket Engine] ws://{lan_ip}:{WS_PORT}")
    print("=" * 62)
    print("  * Keep this window open while using the dashboard.")
    print("  * Open MetaTrader 5 and enable 'Algo Trading' to close orders.")
    print("  * Anyone on this Wi-Fi who opens the link can control it.")
    print("    Use only on a trusted home network.")
    print("=" * 62)

    async with websockets.serve(ws_handler, "0.0.0.0", WS_PORT, origins=allowed_origins(lan_ip)):
        await broadcast_loop()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        print("\n[NEXUS] Shutting down cleanly...")
        if mt5:
            mt5.shutdown()
