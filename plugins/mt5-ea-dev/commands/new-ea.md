---
description: Create a new MT5 Expert Advisor (.mq5) from the plugin's template, adapted to a strategy you describe
argument-hint: <EA name> [strategy description]
---

Create a new MQL5 Expert Advisor.

Arguments: $ARGUMENTS

1. Load the `mql5-ea-development` skill and read its `templates/EA_Template.mq5`.
2. The first word of the arguments is the EA name; the rest describes the strategy. If no strategy is given, ask the user for entry rules, exit rules, timeframe, and risk per trade before writing code. Ask in the language the user writes in.
3. Write `<EAName>.mq5` (in an `Experts/` folder if the project has one, otherwise the current directory). Keep the template's risk sizing, position filtering by magic number, spread check and new-bar logic; replace `GetSignal()` and the signal inputs with the user's strategy. Create indicator handles in `OnInit` and release them in `OnDeinit`.
4. Use a fresh magic number derived from today's date unless the user gave one.
5. Finish with a short summary: inputs added, how entries and exits work, and a reminder to compile in MetaEditor (F7) and backtest with "Every tick based on real ticks".
