//+------------------------------------------------------------------+
//|                                                  EA_Template.mq5 |
//|  Starter Expert Advisor: risk-based lots, one position per magic, |
//|  new-bar signals on closed bars. Replace GetSignal() with your   |
//|  own logic. The sample signal is a moving-average crossover.     |
//+------------------------------------------------------------------+
#property copyright "Your name"
#property version   "1.00"

#include <Trade\Trade.mqh>

//--- inputs
input group "Risk"
input double InpRiskPercent   = 1.0;    // Risk per trade (% of balance), 0 = use fixed lots
input double InpFixedLots     = 0.01;   // Fixed lots when risk is 0
input int    InpStopLossPts   = 300;    // Stop loss (points)
input int    InpTakeProfitPts = 600;    // Take profit (points), 0 = none

input group "Signal"
input int    InpFastMA        = 10;     // Fast MA period
input int    InpSlowMA        = 30;     // Slow MA period

input group "Execution"
input ulong  InpMagic         = 20261211; // Magic number
input int    InpMaxSpreadPts  = 30;     // Max spread to trade (points)
input int    InpSlippagePts   = 10;     // Max deviation (points)

//--- globals
CTrade   trade;
int      hFast = INVALID_HANDLE;
int      hSlow = INVALID_HANDLE;
datetime lastBarTime = 0;

//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpStopLossPts <= 0 || InpFastMA <= 0 || InpSlowMA <= InpFastMA ||
      InpRiskPercent < 0 || (InpRiskPercent == 0 && InpFixedLots <= 0))
     {
      Print("Invalid inputs");
      return(INIT_PARAMETERS_INCORRECT);
     }

   hFast = iMA(_Symbol, _Period, InpFastMA, 0, MODE_EMA, PRICE_CLOSE);
   hSlow = iMA(_Symbol, _Period, InpSlowMA, 0, MODE_EMA, PRICE_CLOSE);
   if(hFast == INVALID_HANDLE || hSlow == INVALID_HANDLE)
     {
      Print("Failed to create indicator handles, error ", GetLastError());
      return(INIT_FAILED);
     }

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(hFast != INVALID_HANDLE) IndicatorRelease(hFast);
   if(hSlow != INVALID_HANDLE) IndicatorRelease(hSlow);
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   if(!IsNewBar())
      return;
   if(!CanTrade())
      return;
   if(CountMyPositions() > 0)
      return;

   int signal = GetSignal();   // 1 = buy, -1 = sell, 0 = none
   if(signal == 0)
      return;

   OpenPosition(signal > 0 ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
  }

//+------------------------------------------------------------------+
//| Signal on closed bars only (index 1 and 2)                       |
//+------------------------------------------------------------------+
int GetSignal()
  {
   double fast[], slow[];
   ArraySetAsSeries(fast, true);
   ArraySetAsSeries(slow, true);
   if(CopyBuffer(hFast, 0, 1, 2, fast) != 2 || CopyBuffer(hSlow, 0, 1, 2, slow) != 2)
      return(0);

   // fast[0] = bar 1 (last closed), fast[1] = bar 2
   if(fast[1] <= slow[1] && fast[0] > slow[0]) return(1);
   if(fast[1] >= slow[1] && fast[0] < slow[0]) return(-1);
   return(0);
  }

//+------------------------------------------------------------------+
bool IsNewBar()
  {
   datetime t = iTime(_Symbol, _Period, 0);
   if(t == 0 || t == lastBarTime)
      return(false);
   lastBarTime = t;
   return(true);
  }

//+------------------------------------------------------------------+
bool CanTrade()
  {
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
      return(false);
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
      return(false);
   int spread = (int)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   if(spread > InpMaxSpreadPts)
     {
      PrintFormat("Spread %d > max %d, skipping", spread, InpMaxSpreadPts);
      return(false);
     }
   return(true);
  }

//+------------------------------------------------------------------+
int CountMyPositions()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         (ulong)PositionGetInteger(POSITION_MAGIC) == InpMagic)
         count++;
     }
   return(count);
  }

//+------------------------------------------------------------------+
//| Lots from risk %, clamped to the symbol's volume rules            |
//+------------------------------------------------------------------+
double CalcLots(const int slPoints)
  {
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   double lots = InpFixedLots;
   if(InpRiskPercent > 0)
     {
      double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tickValue <= 0 || tickSize <= 0)
         return(0);
      double valuePerPointPerLot = tickValue / tickSize * _Point;
      double riskMoney = AccountInfoDouble(ACCOUNT_BALANCE) * InpRiskPercent / 100.0;
      lots = riskMoney / (slPoints * valuePerPointPerLot);
     }

   lots = MathFloor(lots / stepLot) * stepLot;
   if(lots < minLot)
     {
      PrintFormat("Calculated lots %.4f below minimum %.2f, skipping", lots, minLot);
      return(0);
     }
   return(MathMin(lots, maxLot));
  }

//+------------------------------------------------------------------+
void OpenPosition(const ENUM_ORDER_TYPE type)
  {
   int    stopsLevel = (int)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   int    slPts = MathMax(InpStopLossPts, stopsLevel + 1);
   int    tpPts = (InpTakeProfitPts > 0) ? MathMax(InpTakeProfitPts, stopsLevel + 1) : 0;

   double lots = CalcLots(slPts);
   if(lots <= 0)
      return;

   bool   isBuy = (type == ORDER_TYPE_BUY);
   double price = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double sl    = NormalizeDouble(isBuy ? price - slPts * _Point : price + slPts * _Point, _Digits);
   double tp    = (tpPts > 0) ? NormalizeDouble(isBuy ? price + tpPts * _Point : price - tpPts * _Point, _Digits) : 0;

   double margin = 0;
   if(!OrderCalcMargin(type, _Symbol, lots, price, margin) ||
      margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     {
      PrintFormat("Not enough free margin for %.2f lots", lots);
      return;
     }

   bool ok = isBuy ? trade.Buy(lots, _Symbol, price, sl, tp, "EA_Template")
                   : trade.Sell(lots, _Symbol, price, sl, tp, "EA_Template");
   uint rc = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
      PrintFormat("Order failed: retcode %u (%s)", rc, trade.ResultRetcodeDescription());
  }
//+------------------------------------------------------------------+
