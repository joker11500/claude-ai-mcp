---
description: Summarize an MT5 Strategy Tester report (HTML/XML export) and judge whether the results are trustworthy
argument-hint: <path to report file>
---

Analyze this MT5 Strategy Tester report: $ARGUMENTS

1. Read the report. MT5 exports HTML (often UTF-16 encoded: if text looks garbled, convert with `iconv -f UTF-16 -t UTF-8`) or XML/XLSX. If no path is given, ask the user to export it from the Strategy Tester (Backtest tab, right-click, Report, HTML) and give the path.
2. Extract: symbol, timeframe, period, modelling mode and history quality, initial deposit, net profit, profit factor, expected payoff, recovery factor, Sharpe ratio, max balance and equity drawdown (money and %), total trades, win rate, largest loss, max consecutive losses.
3. Show them as a compact table.
4. Give a verdict on how far to trust the result, flagging:
   - modelling mode other than "Every tick based on real ticks", or history quality under 90%
   - fewer than about 100 trades, or a test period under one year
   - equity drawdown much larger than balance drawdown (open losers being held: grid, martingale, no stop loss)
   - profit factor above 3 or a near-straight equity curve (likely curve-fitting)
   - largest loss bigger than several average wins
5. Suggest the next tests: out-of-sample period, other symbols, forward test, walk-forward optimization.

Answer in the user's language.
