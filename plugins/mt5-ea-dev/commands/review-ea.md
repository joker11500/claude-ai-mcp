---
description: Review an MQL5 EA for bugs that lose money or break live trading (risk, order handling, repainting)
argument-hint: <path to .mq5/.mqh file>
---

Review this Expert Advisor: $ARGUMENTS

If no path is given, find `.mq5` files in the project and ask which one to review when there is more than one.

Dispatch the `mql5-reviewer` agent with the file path(s), including any `.mqh` files the EA includes from the project. When it returns, present its findings to the user ordered by severity, in the user's language, and offer to fix them. Do not edit the file until the user agrees.
