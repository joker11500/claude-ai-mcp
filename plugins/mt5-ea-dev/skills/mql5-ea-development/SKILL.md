---
name: mql5-ea-development
description: Use when writing, editing, debugging or reviewing MetaTrader 5 Expert Advisors, indicators or scripts in MQL5 (.mq5/.mqh files), or when the user talks about EA logic, lot sizing, stop loss, magic numbers, CTrade, or the MT5 Strategy Tester.
---

# MQL5 Expert Advisor development

Conventions for writing MT5 EAs that behave the same in the Strategy Tester and on a live account. Follow them unless the user's existing code clearly does otherwise; when it does, match their code and mention the difference once.

## Structure

- Start new EAs from `templates/EA_Template.mq5` in this skill's directory.
- `#property strict` is MQL4 only; do not add it to MQL5.
- Use `#include <Trade\Trade.mqh>` and a global `CTrade trade;`. Call `trade.SetExpertMagicNumber(InpMagic)` and `trade.SetDeviationInPoints(...)` in `OnInit`.
- Put every user-tunable value in an `input` with an `Inp` prefix, grouped with `input group "..."`.
- `OnInit` validates inputs and returns `INIT_PARAMETERS_INCORRECT` on bad values. Release every indicator handle in `OnDeinit` with `IndicatorRelease`.
- Create indicator handles (`iMA`, `iRSI`, `iATR`...) once in `OnInit`, never inside `OnTick`. Read them with `CopyBuffer` into arrays set with `ArraySetAsSeries(buf, true)`, and check that `CopyBuffer` returned the requested count.

## Signals

- Evaluate entry signals once per new bar (compare `iTime(_Symbol, _Period, 0)` with a stored value) unless the strategy truly needs tick logic.
- Use closed bars (index 1 and up) for signals. Reading index 0 repaints and makes backtests lie.

## Orders and positions

- Only ever touch positions whose `POSITION_MAGIC` equals the EA's magic and whose `POSITION_SYMBOL` equals `_Symbol`. Loop positions with `PositionGetTicket(i)` from `PositionsTotal()-1` down to 0.
- Check every `trade.Buy/Sell/PositionModify/PositionClose` result: test the bool and `trade.ResultRetcode()` (`TRADE_RETCODE_DONE` / `TRADE_RETCODE_PLACED`) and `Print` the retcode and `ResultRetcodeDescription()` on failure.
- Normalize prices with `NormalizeDouble(price, _Digits)`. Respect `SYMBOL_TRADE_STOPS_LEVEL` and `SYMBOL_TRADE_FREEZE_LEVEL` when placing or moving SL/TP.
- Before sending, check `SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE)`, `TerminalInfoInteger(TERMINAL_TRADE_ALLOWED)` and `MQLInfoInteger(MQL_TRADE_ALLOWED)`, and the current spread against a max-spread input.
- Account for netting vs hedging accounts (`ACCOUNT_MARGIN_MODE`) when the logic opens more than one position.

## Risk and lot sizing

- Size lots from risk: `lots = riskMoney / (slPoints * tickValuePerPoint)`, where `tickValuePerPoint = SYMBOL_TRADE_TICK_VALUE / SYMBOL_TRADE_TICK_SIZE * _Point`.
- Always clamp to `SYMBOL_VOLUME_MIN`/`SYMBOL_VOLUME_MAX` and round down to `SYMBOL_VOLUME_STEP`. Check margin with `OrderCalcMargin` before sending.
- Never open a position without a stop loss unless the user explicitly asks for that, and say so in a comment when they do.
- Grid, martingale and averaging-down logic must have a hard cap (max positions, max total lots, or max drawdown stop). Point it out if one is missing.

## Testing

- Remind the user to test with "Every tick based on real ticks" before trusting results, and to check the journal for errors such as `[Invalid stops]`, `[Not enough money]`, `[Invalid volume]`.
- `MQLInfoInteger(MQL_TESTER)` lets code behave differently in the tester; avoid that except for logging.
- The plugin cannot compile MQL5 in this environment. Tell the user to compile in MetaEditor (F7) and paste back errors and warnings.
