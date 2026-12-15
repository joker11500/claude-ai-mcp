//+------------------------------------------------------------------+
//|                                        OrderFlowAbsorptionEA.mq5 |
//|                                                                  |
//| Order-flow style EA: volume profile (POC / HVN / value area),    |
//| bar delta, volume bubbles and "absorption at a level" entries.   |
//|                                                                  |
//| Data source                                                      |
//|  - Exchange symbols whose ticks carry TICK_FLAG_BUY/SELL: real   |
//|    traded volume and aggressor side.                             |
//|  - CFD / OTC symbols such as Exness XAUUSDm: proxy only.         |
//|    Volume = tick count, delta = tick rule (up-tick buy,          |
//|    down-tick sell).                                              |
//|  - Depth of market (liquidity heatmap) is NOT used: the Strategy |
//|    Tester has no DOM history, so a DOM rule cannot be backtested.|
//|                                                                  |
//| No lookahead: signals use the last closed bar, levels are built  |
//| from ticks that arrived before that bar, entry is at the next    |
//| bar's open.                                                      |
//|                                                                  |
//| Risk limits (v1.10)                                              |
//|  - Daily loss breaker: equity down InpDailyLossPct from the day  |
//|    start (or from the last breaker) -> close this EA's positions,|
//|    then trade only with the higher-timeframe trend for the rest  |
//|    of the day. No waiting: the next aligned signal is taken.     |
//|  - Kill switch: equity down InpMaxDDPct from its peak -> close   |
//|    this EA's positions and stop trading until reset.             |
//+------------------------------------------------------------------+
#property copyright "joker11500"
#property version   "1.10"
#property description "Absorption at volume-profile levels (POC/HVN/VA/prior-day H-L)."
#property description "Real order flow on exchange feeds; tick-count + tick-rule proxy on CFDs."

#include <Trade\Trade.mqh>

#define LVL_POC 1
#define LVL_HVN 2
#define LVL_VAH 4
#define LVL_VAL 8
#define LVL_PDH 16
#define LVL_PDL 32

#define PFX         "OFA_"
#define PFX_PROFILE "OFA_P_"
#define PFX_LEVEL   "OFA_L_"
#define PFX_BUBBLE  "OFA_B_"
#define PFX_SIGNAL  "OFA_S_"

enum ENUM_FLOW_SOURCE
  {
   FLOW_AUTO     = 0, // Auto: real if the feed has trade ticks
   FLOW_REAL     = 1, // Real volume + aggressor flags
   FLOW_TICKRULE = 2  // Tick count + tick rule (CFD proxy)
  };

enum ENUM_TREND_FILTER
  {
   TREND_OFF           = 0, // Off
   TREND_AFTER_BREAKER = 1, // Only after the daily loss breaker fired today
   TREND_ALWAYS        = 2  // Always
  };

//--- inputs
input group "Safety"
input bool             InpDemoOnly          = true;      // Refuse to run on a real account
input group "Order flow data"
input ENUM_FLOW_SOURCE InpFlowSource        = FLOW_AUTO; // Volume / delta source
input int              InpFlowLookback      = 60;        // Bars for volume / delta statistics
input group "Volume profile"
input double           InpBinSize           = 0.50;      // Bin size in price (0.50 = $0.50 on gold)
input int              InpProfileDays       = 3;         // Completed days in the composite profile
input double           InpHVNMinRatio       = 1.5;       // HVN: bin volume >= ratio x mean bin
input int              InpHVNHalfWidth      = 10;        // HVN: local peak within +/- bins
input int              InpMaxHVN            = 8;         // HVN: keep the strongest N
input double           InpValueAreaPct      = 70.0;      // Value area (%)
input bool             InpUsePriorDayHL     = true;      // Prior-day high / low as levels
input group "Absorption signal"
input int              InpATRPeriod         = 14;        // ATR period (chart timeframe)
input double           InpMinVolRatio       = 1.5;       // Bar volume >= ratio x average
input double           InpMinDeltaZ         = 1.5;       // Aggressive side: |delta z| >= this
input double           InpLevelTolATR       = 0.25;      // Wick reaches level within tol x ATR
input double           InpMaxPierceATR      = 0.50;      // ...and pierces it by at most x ATR
input double           InpMinCloseLoc       = 0.55;      // Rejection: close location in bar (0..1)
input bool             InpRequireStrong     = false;     // Require 2+ level types at the level
input group "Trade management"
input double           InpRiskPercent       = 0.5;       // Risk per trade (% of equity)
input double           InpSLBufferATR       = 0.25;      // SL beyond the absorption wick (x ATR)
input double           InpMinSLATR          = 0.40;      // Minimum SL distance (x ATR)
input double           InpMinRR             = 1.5;       // Minimum reward:risk to a level target
input double           InpMaxRR             = 4.0;       // Reward:risk cap
input double           InpDefaultRR         = 2.0;       // Reward:risk when no level qualifies
input double           InpTPFrontATR        = 0.10;      // Place TP this far before the level (x ATR)
input double           InpBreakEvenR        = 1.0;       // Move SL to entry at +R (0 = off)
input double           InpBELockR           = 0.05;      // Profit locked at break-even (R)
input int              InpMaxBarsInTrade    = 48;        // Time stop in bars (0 = off)
input group "Filters"
input int              InpSessionStartHour  = 7;         // Session start hour (server time)
input int              InpSessionEndHour    = 20;        // Session end hour (server time, = start for 24h)
input int              InpFridayCloseHour   = 20;        // Close on Friday from this hour (-1 = off)
input double           InpMaxSpreadPrice    = 0.40;      // Max spread in price units
input int              InpMaxTradesPerDay   = 0;         // Max new trades per day (0 = no limit)
input int              InpMaxOpenPositions  = 0;         // Max open positions at once (0 = no limit)
input group "Risk limits"
input double           InpDailyLossPct      = 7.0;       // Daily loss breaker: close all at this loss (% equity, 0 = off)
input double           InpMaxDDPct          = 20.0;      // Kill switch: close all and stop at this DD from peak (%, 0 = off)
input bool             InpResetKillSwitch   = false;     // Clear a stored kill-switch stop on start
input ENUM_TREND_FILTER InpTrendFilter      = TREND_AFTER_BREAKER; // Trade only with the trend
input ENUM_TIMEFRAMES  InpTrendTF           = PERIOD_H1; // Trend timeframe
input int              InpTrendFastEMA      = 50;        // Trend: fast EMA
input int              InpTrendSlowEMA      = 200;       // Trend: slow EMA
input group "Execution"
input ulong            InpMagic             = 20261214;  // Magic number
input int              InpSlippagePts       = 30;        // Max deviation (points)
input group "Visuals"
input bool             InpDraw              = true;      // Draw profile, levels, bubbles, signals
input int              InpProfileWidthBars  = 40;        // Profile histogram width (bars)
input int              InpProfileRows       = 120;       // Max histogram rows
input double           InpBubbleMinVolRatio = 1.5;       // Bubble when bar volume ratio >= this
input int              InpMaxBubbles        = 400;       // Max bubbles kept on the chart

//+------------------------------------------------------------------+
//| Price histogram stored as a growable array of bins               |
//+------------------------------------------------------------------+
class CProfile
  {
public:
   int               m_base;      // bin index stored at m_vol[0]
   double            m_vol[];

                     CProfile(void) : m_base(0) {}

   void              Reset(void)
     {
      m_base = 0;
      ArrayFree(m_vol);
     }

   int               Size(void)
     {
      return(ArraySize(m_vol));
     }

   double            At(const int bin)
     {
      int k = bin - m_base;
      if(k < 0 || k >= ArraySize(m_vol))
         return(0.0);
      return(m_vol[k]);
     }

   void              Add(const int bin, const double w)
     {
      int n = ArraySize(m_vol);
      if(n == 0)
        {
         ArrayResize(m_vol, 1, 256);
         m_vol[0] = 0.0;
         m_base   = bin;
         n        = 1;
        }
      if(bin < m_base)
        {
         int    shift = m_base - bin;
         double tmp[];
         ArrayResize(tmp, n + shift);
         ArrayInitialize(tmp, 0.0);
         ArrayCopy(tmp, m_vol, shift, 0, n);
         ArrayResize(m_vol, n + shift, 256);
         ArrayCopy(m_vol, tmp, 0, 0, n + shift);
         m_base = bin;
         n     += shift;
        }
      else
         if(bin >= m_base + n)
           {
            int newSize = bin - m_base + 1;
            ArrayResize(m_vol, newSize, 256);
            for(int k = n; k < newSize; k++)
               m_vol[k] = 0.0;
           }
      m_vol[bin - m_base] += w;
     }
  };

struct SLevel
  {
   double            price;
   int               type;
  };

//--- globals
CTrade   trade;
CProfile g_comp;                      // completed days
CProfile g_dev;                       // today, up to the last processed bar
SLevel   g_levels[];
int      g_hATR            = INVALID_HANDLE;
double   g_bin             = 0.5;
double   g_eps             = 0.0;
bool     g_draw            = false;
int      g_flowMode        = -1;      // 1 = real, 2 = tick rule, -1 = not known yet
datetime g_lastBar         = 0;
datetime g_dayStart        = 0;
double   g_dayStartEquity  = 0.0;
double   g_prevMid         = 0.0;
int      g_prevDir         = 0;
double   g_histVol[];
double   g_histDelta[];
int      g_histCount       = 0;
int      g_histPos         = 0;
double   g_poc             = 0.0;
double   g_vah             = 0.0;
double   g_val             = 0.0;
int      g_hvnCount        = 0;
double   g_lastVol         = 0.0;
double   g_lastVolRatio    = 0.0;
double   g_lastDelta       = 0.0;
double   g_lastDeltaZ      = 0.0;
string   g_status          = "starting";
string   g_lastSignal      = "-";
string   g_bubbles[];
int      g_bubbleHead      = 0;
ulong    g_slTicket[];                // initial-SL cache: position ticket ...
double   g_slValue[];                 // ... and the SL sent with its opening order
int      g_hTrendFast      = INVALID_HANDLE;
int      g_hTrendSlow      = INVALID_HANDLE;
double   g_lossRef         = 0.0;     // equity the daily loss breaker measures from
double   g_peakEquity      = 0.0;     // equity high-water mark for the kill switch
bool     g_halted          = false;   // kill switch fired: no more trading
bool     g_recovery        = false;   // breaker fired today: trend filter on
int      g_breakerToday    = 0;
int      g_breakerTotal    = 0;
bool     g_closeFailWarned = false;
string   g_gvPeak          = "";
string   g_gvHalt          = "";
double   g_ticksPerMinSum  = 0.0;
int      g_ticksPerMinN    = 0;
bool     g_warnedOHLC      = false;
bool     g_warnedNoReal    = false;

//+------------------------------------------------------------------+
int OnInit()
  {
   if(InpBinSize <= 0.0 || InpFlowLookback < 10 || InpProfileDays < 0 ||
      InpHVNMinRatio <= 0.0 || InpHVNHalfWidth < 1 || InpMaxHVN < 0 ||
      InpValueAreaPct <= 0.0 || InpValueAreaPct > 100.0 || InpATRPeriod < 1 ||
      InpMinVolRatio <= 0.0 || InpMinDeltaZ <= 0.0 ||
      InpLevelTolATR < 0.0 || InpMaxPierceATR < 0.0 ||
      InpMinCloseLoc <= 0.0 || InpMinCloseLoc >= 1.0 ||
      InpRiskPercent <= 0.0 || InpRiskPercent > 5.0 ||
      InpSLBufferATR < 0.0 || InpMinSLATR <= 0.0 ||
      InpMinRR <= 0.0 || InpMaxRR < InpMinRR || InpDefaultRR <= 0.0 ||
      InpBreakEvenR < 0.0 || InpBELockR < 0.0 || InpBELockR >= 1.0 ||
      InpSessionStartHour < 0 || InpSessionStartHour > 23 ||
      InpSessionEndHour < 0 || InpSessionEndHour > 23 ||
      InpFridayCloseHour > 23 || InpMaxSpreadPrice <= 0.0 ||
      InpMaxTradesPerDay < 0 || InpMaxOpenPositions < 0 ||
      InpDailyLossPct < 0.0 || InpDailyLossPct >= 100.0 ||
      InpMaxDDPct < 0.0 || InpMaxDDPct >= 100.0 ||
      InpTrendFastEMA < 1 || InpTrendSlowEMA <= InpTrendFastEMA ||
      InpProfileWidthBars < 1 || InpProfileRows < 10 || InpMaxBubbles < 0)
     {
      Print("OrderFlowAbsorptionEA: invalid inputs");
      return(INIT_PARAMETERS_INCORRECT);
     }

   if(InpDemoOnly && !MQLInfoInteger(MQL_TESTER) &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
     {
      Alert("OrderFlowAbsorptionEA: real account blocked (InpDemoOnly = true)");
      return(INIT_FAILED);
     }

   ResetState();

   g_hATR = iATR(_Symbol, _Period, InpATRPeriod);
   if(g_hATR == INVALID_HANDLE)
     {
      Print("Failed to create ATR handle, error ", GetLastError());
      return(INIT_FAILED);
     }
   if(InpTrendFilter != TREND_OFF)
     {
      g_hTrendFast = iMA(_Symbol, InpTrendTF, InpTrendFastEMA, 0, MODE_EMA, PRICE_CLOSE);
      g_hTrendSlow = iMA(_Symbol, InpTrendTF, InpTrendSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
      if(g_hTrendFast == INVALID_HANDLE || g_hTrendSlow == INVALID_HANDLE)
        {
         Print("Failed to create trend EMA handles, error ", GetLastError());
         return(INIT_FAILED);
        }
     }
   InitRiskState();

   g_bin  = MathMax(InpBinSize, SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE));
   g_eps  = _Point * 0.5;
   g_draw = InpDraw && (!MQLInfoInteger(MQL_TESTER) || MQLInfoInteger(MQL_VISUAL_MODE));

   if(InpFlowSource == FLOW_REAL)
      g_flowMode = 1;
   if(InpFlowSource == FLOW_TICKRULE)
      g_flowMode = 2;

   ArrayResize(g_histVol, InpFlowLookback);
   ArrayResize(g_histDelta, InpFlowLookback);
   ArrayInitialize(g_histVol, 0.0);
   ArrayInitialize(g_histDelta, 0.0);

   ArrayResize(g_bubbles, InpMaxBubbles);
   for(int i = 0; i < InpMaxBubbles; i++)
      g_bubbles[i] = "";

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(InpSlippagePts);
   trade.SetTypeFillingBySymbol(_Symbol);

   if(g_draw)
     {
      ChartSetInteger(0, CHART_SHIFT, true);
      ChartSetDouble(0, CHART_SHIFT_SIZE, 25.0);
     }

   WarmUp();
   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(MQLInfoInteger(MQL_TESTER))
      PrintFormat("Risk summary: daily loss breaker fired %d time(s) | kill switch %s | peak equity %.2f",
                  g_breakerTotal, g_halted ? "FIRED" : "not fired", g_peakEquity);
   if(g_hATR != INVALID_HANDLE)
     {
      IndicatorRelease(g_hATR);
      g_hATR = INVALID_HANDLE;
     }
   if(g_hTrendFast != INVALID_HANDLE)
     {
      IndicatorRelease(g_hTrendFast);
      g_hTrendFast = INVALID_HANDLE;
     }
   if(g_hTrendSlow != INVALID_HANDLE)
     {
      IndicatorRelease(g_hTrendSlow);
      g_hTrendSlow = INVALID_HANDLE;
     }
   ObjectsDeleteAll(0, PFX);
   Comment("");
  }

//+------------------------------------------------------------------+
void OnTick()
  {
   CheckRiskLimits();
   ManagePositions();

   datetime t0 = iTime(_Symbol, _Period, 0);
   if(t0 == 0 || t0 == g_lastBar)
      return;
   g_lastBar = t0;
   OnNewBar();
  }

//+------------------------------------------------------------------+
//| Globals keep their values when the chart timeframe changes, so   |
//| OnInit resets them explicitly.                                   |
//+------------------------------------------------------------------+
void ResetState()
  {
   g_comp.Reset();
   g_dev.Reset();
   ArrayFree(g_levels);
   g_flowMode       = -1;
   g_lastBar        = 0;
   g_dayStart       = 0;
   g_dayStartEquity = 0.0;
   g_prevMid        = 0.0;
   g_prevDir        = 0;
   g_histCount      = 0;
   g_histPos        = 0;
   g_poc            = 0.0;
   g_vah            = 0.0;
   g_val            = 0.0;
   g_hvnCount       = 0;
   g_lastVol        = 0.0;
   g_lastVolRatio   = 0.0;
   g_lastDelta      = 0.0;
   g_lastDeltaZ     = 0.0;
   g_status         = "starting";
   g_lastSignal     = "-";
   g_bubbleHead     = 0;
   ArrayFree(g_slTicket);
   ArrayFree(g_slValue);
   g_lossRef        = 0.0;
   g_peakEquity     = 0.0;
   g_halted         = false;
   g_recovery       = false;
   g_breakerToday   = 0;
   g_breakerTotal   = 0;
   g_closeFailWarned = false;
   g_ticksPerMinSum = 0.0;
   g_ticksPerMinN   = 0;
   g_warnedOHLC     = false;
   g_warnedNoReal   = false;
  }

//+------------------------------------------------------------------+
//| Build today's profile and the flow statistics from history so    |
//| the EA does not need hours of live warm-up.                      |
//+------------------------------------------------------------------+
void WarmUp()
  {
   datetime d0 = iTime(_Symbol, PERIOD_D1, 0);
   datetime t0 = iTime(_Symbol, _Period, 0);
   if(d0 == 0 || t0 == 0)
      return;                          // history not ready: OnTick catches up

   g_dayStart       = d0;
   g_dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
   g_lossRef        = g_dayStartEquity;
   RebuildComposite();

   MqlTick ticks[];
   if(t0 > g_dayStart)
     {
      int n = CopyTicksRange(_Symbol, ticks, COPY_TICKS_ALL, (ulong)g_dayStart * 1000, (ulong)t0 * 1000 - 1);
      if(n > 0)
        {
         if(g_flowMode < 0 && n >= 20)
            DetectFlowMode(ticks, n);
         if(g_flowMode > 0)
            AddTicksToProfile(g_dev, ticks, n);
        }
     }

   for(int k = InpFlowLookback; k >= 1; k--)
     {
      datetime a = iTime(_Symbol, _Period, k);
      datetime b = iTime(_Symbol, _Period, k - 1);
      if(a == 0 || b == 0)
         continue;
      int n = CopyTicksRange(_Symbol, ticks, COPY_TICKS_ALL, (ulong)a * 1000, (ulong)b * 1000 - 1);
      if(n <= 0)
         continue;
      if(g_flowMode < 0 && n >= 20)
         DetectFlowMode(ticks, n);
      if(g_flowMode < 0)
         continue;
      double v = 0.0, bu = 0.0, se = 0.0;
      ComputeFlow(ticks, n, v, bu, se);
      PushHist(v, bu - se);
     }

   g_lastBar = t0;
  }

//+------------------------------------------------------------------+
//| Main per-bar logic                                               |
//+------------------------------------------------------------------+
void OnNewBar()
  {
   datetime t1 = iTime(_Symbol, _Period, 1);
   datetime t0 = iTime(_Symbol, _Period, 0);
   datetime d0 = iTime(_Symbol, PERIOD_D1, 0);
   if(t1 == 0 || t0 == 0 || d0 == 0)
      return;

   bool dayBoundary = false;
   if(d0 != g_dayStart)
     {
      g_dayStart       = d0;
      g_dayStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      g_lossRef        = g_dayStartEquity;   // new day: breaker measures from here
      g_recovery       = false;              // and the trend filter goes back to normal
      g_breakerToday   = 0;
      RebuildComposite();
      g_dev.Reset();
      dayBoundary = true;               // composite now contains bar 1: no signal on this bar
     }

   MqlTick ticks[];
   int n = CopyTicksRange(_Symbol, ticks, COPY_TICKS_ALL, (ulong)t1 * 1000, (ulong)t0 * 1000 - 1);
   if(n < 0)
      n = 0;
   if(g_flowMode < 0 && n >= 20)
      DetectFlowMode(ticks, n);
   if(g_flowMode < 0)
     {
      g_status = "waiting for tick data";
      return;
     }
   CheckTickDensity(n);

   double vol = 0.0, buy = 0.0, sell = 0.0;
   ComputeFlow(ticks, n, vol, buy, sell);
   double delta = buy - sell;
   if(g_flowMode == 1 && n > 50 && vol <= 0.0 && !g_warnedNoReal)
     {
      g_warnedNoReal = true;
      Print("WARNING: flow source is REAL but this symbol's ticks carry no aggressor flags. Use Auto or Tick rule.");
     }

   double meanV = 0.0, meanD = 0.0, sdD = 0.0;
   bool   warm     = HistStats(meanV, meanD, sdD);
   double volRatio = (meanV > 0.0) ? vol / meanV : 0.0;
   double deltaZ   = (sdD > 0.0) ? (delta - meanD) / sdD : 0.0;

   double h   = iHigh(_Symbol, _Period, 1);
   double l   = iLow(_Symbol, _Period, 1);
   double c   = iClose(_Symbol, _Period, 1);
   double atr = ATRClosed();

   //--- levels from ticks BEFORE bar 1 (today's developing profile does not hold it yet)
   ComputeLevels();

   int    signal = 0;
   string label  = "";
   string tag    = "";
   if(!warm)
      g_status = StringFormat("warming up %d/%d bars", g_histCount, InpFlowLookback);
   else
     {
      g_status = "scanning";
      if(!dayBoundary && n > 0 && atr > 0.0)
         signal = EvaluateAbsorption(h, l, c, atr, volRatio, deltaZ, label, tag);
     }

   //--- now bar 1 becomes history
   PushHist(vol, delta);
   if(t1 >= g_dayStart)
      AddTicksToProfile(g_dev, ticks, n);

   g_lastVol      = vol;
   g_lastVolRatio = volRatio;
   g_lastDelta    = delta;
   g_lastDeltaZ   = deltaZ;

   if(signal != 0)
     {
      g_lastSignal = StringFormat("%s %s | %s", signal > 0 ? "BUY" : "SELL",
                                  TimeToString(t1, TIME_DATE | TIME_MINUTES), label);
      PrintFormat("Absorption %s | %s | vol x%.2f | delta %+.0f (z %+.2f)",
                  signal > 0 ? "BUY" : "SELL", label, volRatio, delta, deltaZ);
      if(g_draw)
         DrawSignal(t1, signal, h, l, atr, label);
      if(CanOpenNewTrade() && TrendAllows(signal))
         OpenTrade(signal, h, l, atr, tag);
     }

   if(g_draw)
     {
      DrawBubble(t1, c, delta, volRatio);
      ComputeLevels();                  // include bar 1, for display only
      DrawProfileAndLevels();
      ChartRedraw(0);
     }
   if(g_draw || !MQLInfoInteger(MQL_TESTER))
      UpdateDashboard();
  }

//+------------------------------------------------------------------+
//| Flow source detection                                            |
//+------------------------------------------------------------------+
void DetectFlowMode(const MqlTick &ticks[], const int n)
  {
   if(InpFlowSource != FLOW_AUTO)
      return;
   int flagged = 0;
   for(int i = 0; i < n; i++)
      if((ticks[i].flags & (TICK_FLAG_BUY | TICK_FLAG_SELL)) != 0)
         flagged++;
   g_flowMode = (flagged >= 10) ? 1 : 2;
   PrintFormat("Flow source: %s (%d of %d ticks carry aggressor flags)",
               g_flowMode == 1 ? "REAL volume + aggressor" : "TICK-RULE PROXY", flagged, n);
  }

//+------------------------------------------------------------------+
//| Volume and buy/sell split of one bar's ticks                     |
//+------------------------------------------------------------------+
void ComputeFlow(const MqlTick &ticks[], const int n, double &vol, double &buy, double &sell)
  {
   vol  = 0.0;
   buy  = 0.0;
   sell = 0.0;

   if(g_flowMode == 1)
     {
      for(int i = 0; i < n; i++)
        {
         uint   f = ticks[i].flags;
         double v = (ticks[i].volume_real > 0.0) ? ticks[i].volume_real : (double)ticks[i].volume;
         if((f & TICK_FLAG_BUY) != 0)
           {
            buy += v;
            vol += v;
           }
         else
            if((f & TICK_FLAG_SELL) != 0)
              {
               sell += v;
               vol  += v;
              }
        }
      return;
     }

   //--- tick rule on the mid price; an unchanged tick keeps the previous direction
   for(int i = 0; i < n; i++)
     {
      if(ticks[i].bid <= 0.0 || ticks[i].ask <= 0.0)
         continue;
      double mid = 0.5 * (ticks[i].bid + ticks[i].ask);
      int    dir = 0;
      if(g_prevMid > 0.0)
        {
         if(mid > g_prevMid + g_eps)
            dir = 1;
         else
            if(mid < g_prevMid - g_eps)
               dir = -1;
            else
               dir = g_prevDir;
        }
      if(dir > 0)
         buy += 1.0;
      else
         if(dir < 0)
            sell += 1.0;
      vol += 1.0;
      g_prevMid = mid;
      if(dir != 0)
         g_prevDir = dir;
     }
  }

//+------------------------------------------------------------------+
//| Volume-at-price                                                  |
//+------------------------------------------------------------------+
int PriceToBin(const double price)
  {
   return((int)MathFloor(price / g_bin + 1e-9));
  }

double BinBottom(const int bin) { return(bin * g_bin); }
double BinTop(const int bin)    { return((bin + 1) * g_bin); }
double BinMid(const int bin)    { return((bin + 0.5) * g_bin); }

void AddTicksToProfile(CProfile &p, const MqlTick &ticks[], const int n)
  {
   for(int i = 0; i < n; i++)
     {
      double price = 0.0, w = 0.0;
      if(g_flowMode == 1)
        {
         if((ticks[i].flags & (TICK_FLAG_BUY | TICK_FLAG_SELL)) == 0 || ticks[i].last <= 0.0)
            continue;
         price = ticks[i].last;
         w     = (ticks[i].volume_real > 0.0) ? ticks[i].volume_real : (double)ticks[i].volume;
        }
      else
        {
         if(ticks[i].bid <= 0.0)
            continue;
         price = ticks[i].bid;           // charts are bid-based
         w     = 1.0;
        }
      if(w > 0.0)
         p.Add(PriceToBin(price), w);
     }
  }

void RebuildComposite()
  {
   g_comp.Reset();
   if(InpProfileDays <= 0)
      return;
   MqlTick ticks[];
   for(int k = 1; k <= InpProfileDays; k++)
     {
      datetime ds = iTime(_Symbol, PERIOD_D1, k);
      datetime de = iTime(_Symbol, PERIOD_D1, k - 1);
      if(ds == 0 || de == 0)
         break;
      int n = CopyTicksRange(_Symbol, ticks, COPY_TICKS_ALL, (ulong)ds * 1000, (ulong)de * 1000 - 1);
      if(n <= 0)
         continue;
      if(g_flowMode < 0 && n >= 20)
         DetectFlowMode(ticks, n);
      if(g_flowMode > 0)
         AddTicksToProfile(g_comp, ticks, n);
     }
  }

bool CombinedRange(int &lo, int &hi)
  {
   bool any = false;
   lo = 0;
   hi = -1;
   if(g_comp.Size() > 0)
     {
      lo  = g_comp.m_base;
      hi  = g_comp.m_base + g_comp.Size() - 1;
      any = true;
     }
   if(g_dev.Size() > 0)
     {
      int dlo = g_dev.m_base;
      int dhi = g_dev.m_base + g_dev.Size() - 1;
      if(!any)
        {
         lo  = dlo;
         hi  = dhi;
         any = true;
        }
      else
        {
         lo = MathMin(lo, dlo);
         hi = MathMax(hi, dhi);
        }
     }
   return(any);
  }

//+------------------------------------------------------------------+
//| POC, value area, strongest HVNs and prior-day high/low           |
//+------------------------------------------------------------------+
void AddLevel(const double price, const int type)
  {
   if(price <= 0.0)
      return;
   int n = ArraySize(g_levels);
   ArrayResize(g_levels, n + 1, 32);
   g_levels[n].price = price;
   g_levels[n].type  = type;
  }

void AddPriorDayLevels()
  {
   if(!InpUsePriorDayHL)
      return;
   double pdh = iHigh(_Symbol, PERIOD_D1, 1);
   double pdl = iLow(_Symbol, PERIOD_D1, 1);
   if(pdh > 0.0)
      AddLevel(pdh, LVL_PDH);
   if(pdl > 0.0)
      AddLevel(pdl, LVL_PDL);
  }

void ComputeLevels()
  {
   ArrayResize(g_levels, 0);
   g_poc      = 0.0;
   g_vah      = 0.0;
   g_val      = 0.0;
   g_hvnCount = 0;

   int lo = 0, hi = -1;
   if(!CombinedRange(lo, hi))
     {
      AddPriorDayLevels();
      return;
     }
   int n = hi - lo + 1;
   double v[];
   ArrayResize(v, n);
   double total = 0.0, sumNZ = 0.0;
   int    cntNZ = 0, pocK = 0;
   for(int k = 0; k < n; k++)
     {
      v[k] = g_comp.At(lo + k) + g_dev.At(lo + k);
      total += v[k];
      if(v[k] > 0.0)
        {
         sumNZ += v[k];
         cntNZ++;
        }
      if(v[k] > v[pocK])
         pocK = k;
     }
   if(total <= 0.0 || cntNZ == 0)
     {
      AddPriorDayLevels();
      return;
     }

   //--- POC
   g_poc = BinMid(lo + pocK);
   AddLevel(g_poc, LVL_POC);

   //--- value area: grow from the POC toward the heavier neighbour
   double target = total * InpValueAreaPct / 100.0;
   double acc    = v[pocK];
   int    up = pocK, dn = pocK;
   while(acc < target && (up < n - 1 || dn > 0))
     {
      double vu = (up < n - 1) ? v[up + 1] : -1.0;
      double vd = (dn > 0) ? v[dn - 1] : -1.0;
      if(vu >= vd)
        {
         up++;
         acc += v[up];
        }
      else
        {
         dn--;
         acc += v[dn];
        }
     }
   g_vah = BinTop(lo + up);
   g_val = BinBottom(lo + dn);
   AddLevel(g_vah, LVL_VAH);
   AddLevel(g_val, LVL_VAL);

   //--- HVN candidates: local peaks above the threshold (POC excluded)
   double thr = InpHVNMinRatio * sumNZ / cntNZ;
   int    w   = InpHVNHalfWidth;
   int    candBin[];
   double candVol[];
   int    nc = 0;
   for(int k = 0; k < n; k++)
     {
      if(k == pocK || v[k] < thr)
         continue;
      bool peak = true;
      int  j0 = MathMax(0, k - w), j1 = MathMin(n - 1, k + w);
      for(int j = j0; j <= j1 && peak; j++)
        {
         if(j == k)
            continue;
         if(v[j] > v[k] || (j < k && v[j] == v[k]))
            peak = false;
        }
      if(!peak)
         continue;
      ArrayResize(candBin, nc + 1, 64);
      ArrayResize(candVol, nc + 1, 64);
      candBin[nc] = lo + k;
      candVol[nc] = v[k];
      nc++;
     }

   //--- keep the strongest InpMaxHVN
   for(int pick = 0; pick < InpMaxHVN && pick < nc; pick++)
     {
      int best = -1;
      for(int i = 0; i < nc; i++)
         if(candVol[i] >= 0.0 && (best < 0 || candVol[i] > candVol[best]))
            best = i;
      if(best < 0)
         break;
      AddLevel(BinMid(candBin[best]), LVL_HVN);
      candVol[best] = -1.0;
      g_hvnCount++;
     }

   AddPriorDayLevels();
  }

//+------------------------------------------------------------------+
//| Level helpers                                                    |
//+------------------------------------------------------------------+
void AppendTag(string &s, const string t)
  {
   if(StringLen(s) > 0)
      s += "+";
   s += t;
  }

string LevelText(const int bits)
  {
   string s = "";
   if((bits & LVL_POC) != 0)
      AppendTag(s, "POC");
   if((bits & LVL_HVN) != 0)
      AppendTag(s, "HVN");
   if((bits & LVL_VAH) != 0)
      AppendTag(s, "VAH");
   if((bits & LVL_VAL) != 0)
      AppendTag(s, "VAL");
   if((bits & LVL_PDH) != 0)
      AppendTag(s, "PDH");
   if((bits & LVL_PDL) != 0)
      AppendTag(s, "PDL");
   return(s);
  }

int BitCount(int x)
  {
   int c = 0;
   while(x != 0)
     {
      c += (x & 1);
      x >>= 1;
     }
   return(c);
  }

int LevelBitsNear(const double price, const double tol)
  {
   int bits = 0;
   for(int i = 0; i < ArraySize(g_levels); i++)
      if(MathAbs(g_levels[i].price - price) <= tol)
         bits |= g_levels[i].type;
   return(bits);
  }

//--- support: the low reached L (within tol) but did not pierce it by more than "pierce"
//--- resistance: mirror for the high
int FindLevel(const double extreme, const double tol, const double pierce, const bool support)
  {
   int    best  = -1;
   double bestD = DBL_MAX;
   for(int i = 0; i < ArraySize(g_levels); i++)
     {
      double L  = g_levels[i].price;
      bool   ok = support ? (extreme <= L + tol && extreme >= L - pierce)
                          : (extreme >= L - tol && extreme <= L + pierce);
      if(!ok)
         continue;
      double d = MathAbs(extreme - L);
      if(d < bestD)
        {
         bestD = d;
         best  = i;
        }
     }
   return(best);
  }

//+------------------------------------------------------------------+
//| Absorption: heavy aggression into a level, price rejects it      |
//| Returns 1 = buy, -1 = sell, 0 = none                             |
//+------------------------------------------------------------------+
int EvaluateAbsorption(const double h, const double l, const double c, const double atr,
                       const double volRatio, const double deltaZ, string &label, string &tag)
  {
   label = "";
   tag   = "";
   double range = h - l;
   if(range <= 0.0 || volRatio < InpMinVolRatio)
      return(0);
   double clv    = (c - l) / range;
   double tol    = InpLevelTolATR * atr;
   double pierce = InpMaxPierceATR * atr;

   //--- sellers aggressive, low tagged support, close back above it
   if(deltaZ <= -InpMinDeltaZ && clv >= InpMinCloseLoc)
     {
      int i = FindLevel(l, tol, pierce, true);
      if(i >= 0 && c >= g_levels[i].price)
        {
         int  bits   = LevelBitsNear(g_levels[i].price, tol);
         bool strong = (BitCount(bits) >= 2);
         if(!InpRequireStrong || strong)
           {
            label = "ABSORPTION @ " + LevelText(bits) + (strong ? " | STRONG LIQUIDITY" : "");
            tag   = "BUY " + LevelText(bits) + (strong ? " S" : "");
            return(1);
           }
        }
     }

   //--- buyers aggressive, high tagged resistance, close back below it
   if(deltaZ >= InpMinDeltaZ && clv <= 1.0 - InpMinCloseLoc)
     {
      int i = FindLevel(h, tol, pierce, false);
      if(i >= 0 && c <= g_levels[i].price)
        {
         int  bits   = LevelBitsNear(g_levels[i].price, tol);
         bool strong = (BitCount(bits) >= 2);
         if(!InpRequireStrong || strong)
           {
            label = "ABSORPTION @ " + LevelText(bits) + (strong ? " | STRONG LIQUIDITY" : "");
            tag   = "SELL " + LevelText(bits) + (strong ? " S" : "");
            return(-1);
           }
        }
     }
   return(0);
  }

//+------------------------------------------------------------------+
//| Flow statistics (ring buffer of the last InpFlowLookback bars)   |
//+------------------------------------------------------------------+
void PushHist(const double v, const double d)
  {
   g_histVol[g_histPos]   = v;
   g_histDelta[g_histPos] = d;
   g_histPos = (g_histPos + 1) % InpFlowLookback;
   if(g_histCount < InpFlowLookback)
      g_histCount++;
  }

bool HistStats(double &meanV, double &meanD, double &sdD)
  {
   meanV = 0.0;
   meanD = 0.0;
   sdD   = 0.0;
   int m = g_histCount;
   if(m < 2)
      return(false);
   double sv = 0.0, sd = 0.0;
   for(int i = 0; i < m; i++)
     {
      sv += g_histVol[i];
      sd += g_histDelta[i];
     }
   meanV = sv / m;
   meanD = sd / m;
   double ss = 0.0;
   for(int i = 0; i < m; i++)
     {
      double e = g_histDelta[i] - meanD;
      ss += e * e;
     }
   sdD = MathSqrt(ss / (m - 1));
   return(m >= InpFlowLookback);
  }

double ATRClosed()
  {
   double buf[];
   if(CopyBuffer(g_hATR, 0, 1, 1, buf) != 1)
      return(0.0);
   return(buf[0]);
  }

void CheckTickDensity(const int n)
  {
   if(g_warnedOHLC || !MQLInfoInteger(MQL_TESTER))
      return;
   double minutes = PeriodSeconds() / 60.0;
   if(minutes <= 0.0)
      return;
   g_ticksPerMinSum += n / minutes;
   g_ticksPerMinN++;
   if(g_ticksPerMinN == 200 && g_ticksPerMinSum / g_ticksPerMinN <= 4.5)
     {
      g_warnedOHLC = true;
      PrintFormat("WARNING: only %.1f ticks per minute. The tester seems to build ticks from OHLC, so the "
                  "order-flow numbers are meaningless. Use 'Every tick based on real ticks'.",
                  g_ticksPerMinSum / g_ticksPerMinN);
     }
  }

//+------------------------------------------------------------------+
//| Trading filters                                                  |
//+------------------------------------------------------------------+
bool InSession()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(InpSessionStartHour == InpSessionEndHour)
      return(true);
   if(InpSessionStartHour < InpSessionEndHour)
      return(h >= InpSessionStartHour && h < InpSessionEndHour);
   return(h >= InpSessionStartHour || h < InpSessionEndHour);
  }

bool IsFridayClose()
  {
   if(InpFridayCloseHour < 0)
      return(false);
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   return(dt.day_of_week == 5 && dt.hour >= InpFridayCloseHour);
  }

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

int TradesToday()
  {
   datetime from = (g_dayStart > 0) ? g_dayStart : iTime(_Symbol, PERIOD_D1, 0);
   if(from == 0 || !HistorySelect(from, TimeCurrent() + 60))
      return(0);
   int cnt = 0;
   for(int i = HistoryDealsTotal() - 1; i >= 0; i--)
     {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0)
         continue;
      if(HistoryDealGetString(d, DEAL_SYMBOL) != _Symbol)
         continue;
      if((ulong)HistoryDealGetInteger(d, DEAL_MAGIC) != InpMagic)
         continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) == DEAL_ENTRY_IN)
         cnt++;
     }
   return(cnt);
  }

bool CanOpenNewTrade()
  {
   if(g_halted)
     {
      g_status = StringFormat("STOPPED: kill switch (%.1f%% drawdown from peak)", InpMaxDDPct);
      return(false);
     }
   if(!TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) || !MQLInfoInteger(MQL_TRADE_ALLOWED))
     {
      g_status = "auto-trading disabled";
      return(false);
     }
   if(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_MODE) != SYMBOL_TRADE_MODE_FULL)
     {
      g_status = "symbol not fully tradable";
      return(false);
     }
   if(!InSession())
     {
      g_status = "signal outside session";
      return(false);
     }
   if(IsFridayClose())
     {
      g_status = "Friday close window";
      return(false);
     }
   if(InpMaxOpenPositions > 0 && CountMyPositions() >= InpMaxOpenPositions)
     {
      g_status = "max open positions reached";
      return(false);
     }
   ENUM_ACCOUNT_MARGIN_MODE mm = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(mm != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING && PositionSelect(_Symbol))
     {
      g_status = "netting account: symbol already has a position";
      return(false);
     }
   double spread = SymbolInfoDouble(_Symbol, SYMBOL_ASK) - SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(spread > InpMaxSpreadPrice)
     {
      g_status = StringFormat("spread %s > max %s", DoubleToString(spread, _Digits),
                              DoubleToString(InpMaxSpreadPrice, _Digits));
      return(false);
     }
   if(InpMaxTradesPerDay > 0 && TradesToday() >= InpMaxTradesPerDay)
     {
      g_status = "max trades per day reached";
      return(false);
     }
   return(true);
  }

//+------------------------------------------------------------------+
//| Trend on the trend timeframe, closed bar only:                   |
//| +1 = fast EMA > slow EMA and close > fast EMA, -1 = mirror,      |
//| 0 = no clear trend (or data not ready).                          |
//+------------------------------------------------------------------+
int TrendDir()
  {
   if(g_hTrendFast == INVALID_HANDLE || g_hTrendSlow == INVALID_HANDLE)
      return(0);
   double f[1], s[1];
   if(CopyBuffer(g_hTrendFast, 0, 1, 1, f) != 1 || CopyBuffer(g_hTrendSlow, 0, 1, 1, s) != 1)
      return(0);
   double c = iClose(_Symbol, InpTrendTF, 1);
   if(c <= 0.0 || f[0] <= 0.0 || s[0] <= 0.0)
      return(0);
   if(f[0] > s[0] && c > f[0])
      return(1);
   if(f[0] < s[0] && c < f[0])
      return(-1);
   return(0);
  }

string TrendText(const int t)
  {
   if(t > 0)
      return("UP");
   if(t < 0)
      return("DOWN");
   return("none");
  }

bool TrendAllows(const int dir)
  {
   bool use = (InpTrendFilter == TREND_ALWAYS) ||
              (InpTrendFilter == TREND_AFTER_BREAKER && g_recovery);
   if(!use)
      return(true);
   int t = TrendDir();
   if(t == dir)
      return(true);
   g_status = StringFormat("%s signal skipped: %s trend is %s", dir > 0 ? "BUY" : "SELL",
                           EnumToString(InpTrendTF), TrendText(t));
   PrintFormat("Trend filter: %s", g_status);
   return(false);
  }

//+------------------------------------------------------------------+
//| Risk limits, checked on every tick                               |
//+------------------------------------------------------------------+
void InitRiskState()
  {
   string key = "OFA." + IntegerToString((long)InpMagic) + "." + _Symbol;
   g_gvPeak = key + ".peak";
   g_gvHalt = key + ".halt";
   if(MQLInfoInteger(MQL_TESTER) || InpResetKillSwitch)
     {
      GlobalVariableDel(g_gvPeak);
      GlobalVariableDel(g_gvHalt);
     }
   double eq    = AccountInfoDouble(ACCOUNT_EQUITY);
   g_peakEquity = eq;
   if(GlobalVariableCheck(g_gvPeak))
      g_peakEquity = MathMax(eq, GlobalVariableGet(g_gvPeak));
   g_halted  = GlobalVariableCheck(g_gvHalt) && GlobalVariableGet(g_gvHalt) > 0.0;
   g_lossRef = eq;
   if(g_halted)
      Print("Kill switch is active from an earlier run: no new trades. Set InpResetKillSwitch = true to clear it.");
  }

int CloseAllMine(const string why)
  {
   int left = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic)
         continue;
      if(!ClosePos(tk, why))
         left++;
     }
   return(left);
  }

void CheckRiskLimits()
  {
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq <= 0.0)
      return;
   if(g_lossRef <= 0.0)
      g_lossRef = eq;
   if(eq > g_peakEquity)
     {
      g_peakEquity = eq;
      if(!MQLInfoInteger(MQL_TESTER))
         GlobalVariableSet(g_gvPeak, g_peakEquity);
     }

   //--- kill switch: drawdown from the equity peak
   if(!g_halted && InpMaxDDPct > 0.0 && eq <= g_peakEquity * (1.0 - InpMaxDDPct / 100.0))
     {
      g_halted = true;
      GlobalVariableSet(g_gvHalt, 1.0);
      PrintFormat("KILL SWITCH: equity %.2f is %.2f%% below peak %.2f. Closing all positions, trading stopped.",
                  eq, 100.0 * (1.0 - eq / g_peakEquity), g_peakEquity);
     }
   if(g_halted)
     {
      if(CountMyPositions() > 0 && CloseAllMine("kill switch") > 0 && !g_closeFailWarned)
        {
         g_closeFailWarned = true;
         Print("Kill switch: some positions could not be closed yet, retrying on every tick.");
        }
      return;
     }

   //--- daily loss breaker
   if(InpDailyLossPct <= 0.0 || eq > g_lossRef * (1.0 - InpDailyLossPct / 100.0))
      return;
   if(CountMyPositions() > 0 && CloseAllMine("daily loss breaker") > 0)
     {
      if(!g_closeFailWarned)
        {
         g_closeFailWarned = true;
         Print("Daily loss breaker: some positions could not be closed yet, retrying on every tick.");
        }
      return;                           // keep the old reference until everything is closed
     }
   g_closeFailWarned = false;
   double after = AccountInfoDouble(ACCOUNT_EQUITY);
   g_breakerToday++;
   g_breakerTotal++;
   g_recovery = (InpTrendFilter == TREND_AFTER_BREAKER || InpTrendFilter == TREND_ALWAYS);
   PrintFormat("DAILY LOSS BREAKER #%d today: equity %.2f is %.2f%% below %.2f. All positions closed. "
               "Next trades need the %s trend (now %s).",
               g_breakerToday, after, 100.0 * (1.0 - after / g_lossRef), g_lossRef,
               EnumToString(InpTrendTF), TrendText(TrendDir()));
   g_lossRef = after;                   // the next breaker measures from here
   g_status  = "daily loss breaker: waiting for a signal with the trend";
  }

//+------------------------------------------------------------------+
//| Lots from risk % of equity; 0 = skip                             |
//+------------------------------------------------------------------+
double LotsForRisk(const ENUM_ORDER_TYPE type, const double entry, const double sl)
  {
   double target = AccountInfoDouble(ACCOUNT_EQUITY) * InpRiskPercent / 100.0;
   double pl1    = 0.0;
   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, sl, pl1) || pl1 >= 0.0)
      return(0.0);
   double lossPerLot = -pl1;
   double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(step <= 0.0)
      return(0.0);
   double lots = MathFloor(target / lossPerLot / step) * step;
   if(lots < vmin)
     {
      //--- the minimum lot would risk too much: skip instead of silently over-risking
      if(vmin * lossPerLot > 1.25 * target)
        {
         PrintFormat("Skip: min lot %.2f risks %.2f > 1.25 x target %.2f", vmin, vmin * lossPerLot, target);
         return(0.0);
        }
      lots = vmin;
     }
   lots = MathMin(lots, vmax);
   int digits = (int)MathMax(0.0, MathCeil(-MathLog10(step)));
   return(NormalizeDouble(lots, digits));
  }

//+------------------------------------------------------------------+
//| TP at the nearest level that gives at least InpMinRR             |
//+------------------------------------------------------------------+
double TargetPrice(const int dir, const double entry, const double risk, const double atr)
  {
   double front      = InpTPFrontATR * atr;
   double best       = 0.0;
   double bestReward = 0.0;
   bool   found      = false;
   for(int i = 0; i < ArraySize(g_levels); i++)
     {
      double L      = g_levels[i].price;
      double cand   = (dir > 0) ? L - front : L + front;
      double reward = (dir > 0) ? cand - entry : entry - cand;
      if(reward < InpMinRR * risk)
         continue;
      if(!found || reward < bestReward)
        {
         bestReward = reward;
         best       = cand;
         found      = true;
        }
     }
   if(!found)
      return((dir > 0) ? entry + InpDefaultRR * risk : entry - InpDefaultRR * risk);
   if(bestReward > InpMaxRR * risk)
      return((dir > 0) ? entry + InpMaxRR * risk : entry - InpMaxRR * risk);
   return(best);
  }

//+------------------------------------------------------------------+
void OpenTrade(const int dir, const double h, const double l, const double atr, const string tag)
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0)
      return;

   bool   buy   = (dir > 0);
   double entry = buy ? ask : bid;
   double sl    = buy ? l - InpSLBufferATR * atr : h + InpSLBufferATR * atr;
   double risk  = buy ? entry - sl : sl - entry;
   if(risk <= 0.0)
     {
      g_status = "price already beyond the stop level";
      return;
     }

   double minDist = (double)(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point + (ask - bid);
   double minRisk = MathMax(InpMinSLATR * atr, minDist);
   if(risk < minRisk)
     {
      risk = minRisk;
      sl   = buy ? entry - risk : entry + risk;
     }

   double tp = TargetPrice(dir, entry, risk, atr);
   if(MathAbs(tp - entry) < minDist)
      tp = buy ? entry + InpDefaultRR * risk : entry - InpDefaultRR * risk;
   sl = NormalizeDouble(sl, _Digits);
   tp = NormalizeDouble(tp, _Digits);

   ENUM_ORDER_TYPE type = buy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   double lots = LotsForRisk(type, entry, sl);
   if(lots <= 0.0)
     {
      g_status = "skipped: lot size";
      return;
     }

   double margin = 0.0;
   if(!OrderCalcMargin(type, _Symbol, lots, entry, margin) ||
      margin > AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     {
      PrintFormat("Not enough free margin for %.2f lots", lots);
      g_status = "skipped: margin";
      return;
     }

   string cmt = StringSubstr("OFA " + tag, 0, 31);
   bool   ok  = buy ? trade.Buy(lots, _Symbol, entry, sl, tp, cmt)
                    : trade.Sell(lots, _Symbol, entry, sl, tp, cmt);
   uint   rc  = trade.ResultRetcode();
   if(!ok || (rc != TRADE_RETCODE_DONE && rc != TRADE_RETCODE_PLACED))
     {
      PrintFormat("Order failed: retcode %u (%s)", rc, trade.ResultRetcodeDescription());
      g_status = "order failed";
      return;
     }
   g_status = StringFormat("opened %s %.2f lots | SL %s | TP %s (%.2fR)", buy ? "BUY" : "SELL", lots,
                           DoubleToString(sl, _Digits), DoubleToString(tp, _Digits),
                           MathAbs(tp - entry) / risk);
  }

//+------------------------------------------------------------------+
//| SL sent with the opening order (the EA always sends one)         |
//+------------------------------------------------------------------+
double InitialSL(const ulong posTicket)
  {
   int n = ArraySize(g_slTicket);
   for(int i = 0; i < n; i++)
      if(g_slTicket[i] == posTicket)
         return(g_slValue[i]);
   if(!PositionSelectByTicket(posTicket))
      return(0.0);
   ulong  id  = (ulong)PositionGetInteger(POSITION_IDENTIFIER);
   double sl0 = 0.0;
   if(HistoryOrderSelect(id))
      sl0 = HistoryOrderGetDouble(id, ORDER_SL);
   if(sl0 <= 0.0)
      sl0 = PositionGetDouble(POSITION_SL);
   if(n >= 256)
     {
      //--- old entries belong to closed positions: start over
      ArrayFree(g_slTicket);
      ArrayFree(g_slValue);
      n = 0;
     }
   ArrayResize(g_slTicket, n + 1, 32);
   ArrayResize(g_slValue, n + 1, 32);
   g_slTicket[n] = posTicket;
   g_slValue[n]  = sl0;
   return(sl0);
  }

bool ClosePos(const ulong ticket, const string why)
  {
   if(!trade.PositionClose(ticket))
     {
      PrintFormat("Close (%s) failed: retcode %u (%s)", why, trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return(false);
     }
   PrintFormat("Closed #%s: %s", IntegerToString((long)ticket), why);
   return(true);
  }

void ManagePositions()
  {
   bool   friday = IsFridayClose();
   double bid    = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask    = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double stopsD = (double)(SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + 1) * _Point;
   double frzD   = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL) * _Point;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0)
         continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol ||
         (ulong)PositionGetInteger(POSITION_MAGIC) != InpMagic)
         continue;

      bool     isBuy = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double   open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double   sl    = PositionGetDouble(POSITION_SL);
      double   tp    = PositionGetDouble(POSITION_TP);
      datetime ot    = (datetime)PositionGetInteger(POSITION_TIME);

      if(friday)
        {
         ClosePos(tk, "Friday close");
         continue;
        }
      if(InpMaxBarsInTrade > 0 && iBarShift(_Symbol, _Period, ot) >= InpMaxBarsInTrade)
        {
         ClosePos(tk, "time stop");
         continue;
        }
      if(InpBreakEvenR <= 0.0)
         continue;

      double sl0 = InitialSL(tk);
      double r0  = MathAbs(open - sl0);
      if(sl0 <= 0.0 || r0 <= 0.0)
         continue;

      //--- do not touch stops inside the freeze level
      double px = isBuy ? bid : ask;
      if(frzD > 0.0 && ((sl > 0.0 && MathAbs(px - sl) <= frzD) || (tp > 0.0 && MathAbs(tp - px) <= frzD)))
         continue;

      if(isBuy && bid >= open + InpBreakEvenR * r0)
        {
         double nsl = NormalizeDouble(open + InpBELockR * r0, _Digits);
         if((sl == 0.0 || nsl > sl + g_eps) && nsl <= bid - stopsD)
            ModifySL(tk, nsl, tp);
        }
      else
         if(!isBuy && ask <= open - InpBreakEvenR * r0)
           {
            double nsl = NormalizeDouble(open - InpBELockR * r0, _Digits);
            if((sl == 0.0 || nsl < sl - g_eps) && nsl >= ask + stopsD)
               ModifySL(tk, nsl, tp);
           }
     }
  }

bool ModifySL(const ulong ticket, const double sl, const double tp)
  {
   if(!trade.PositionModify(ticket, sl, tp) || trade.ResultRetcode() != TRADE_RETCODE_DONE)
     {
      PrintFormat("Modify SL failed: retcode %u (%s)", trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return(false);
     }
   return(true);
  }

//+------------------------------------------------------------------+
//| Drawing (live chart or visual tester only)                       |
//+------------------------------------------------------------------+
bool RowHasHVN(const double pLo, const double pHi)
  {
   for(int i = 0; i < ArraySize(g_levels); i++)
      if(g_levels[i].type == LVL_HVN && g_levels[i].price >= pLo && g_levels[i].price < pHi)
         return(true);
   return(false);
  }

void DrawProfileAndLevels()
  {
   ObjectsDeleteAll(0, PFX_PROFILE);
   ObjectsDeleteAll(0, PFX_LEVEL);

   int lo = 0, hi = -1;
   if(!CombinedRange(lo, hi))
      return;
   int nb         = hi - lo + 1;
   int binsPerRow = (int)MathMax(1.0, MathCeil((double)nb / InpProfileRows));
   int rows       = (nb + binsPerRow - 1) / binsPerRow;

   double rowVol[];
   ArrayResize(rowVol, rows);
   ArrayInitialize(rowVol, 0.0);
   for(int k = 0; k < nb; k++)
      rowVol[k / binsPerRow] += g_comp.At(lo + k) + g_dev.At(lo + k);
   double maxRow = 0.0;
   for(int r = 0; r < rows; r++)
      maxRow = MathMax(maxRow, rowVol[r]);
   if(maxRow <= 0.0)
      return;

   int      per      = PeriodSeconds();
   datetime tStart   = (datetime)(iTime(_Symbol, _Period, 0) + 2 * per);
   long     widthSec = (long)InpProfileWidthBars * per;

   for(int r = 0; r < rows; r++)
     {
      if(rowVol[r] <= 0.0)
         continue;
      double   pLo  = BinBottom(lo + r * binsPerRow);
      double   pHi  = BinBottom(lo + MathMin(nb, (r + 1) * binsPerRow));
      datetime tEnd = (datetime)(tStart + (long)MathMax(1.0, widthSec * rowVol[r] / maxRow));
      double   mid  = 0.5 * (pLo + pHi);
      color    col  = clrDimGray;
      if(g_poc >= pLo && g_poc < pHi)
         col = clrGold;
      else
         if(RowHasHVN(pLo, pHi))
            col = clrDarkOrange;
         else
            if(mid >= g_val && mid <= g_vah)
               col = clrSteelBlue;

      string name = PFX_PROFILE + IntegerToString(r);
      if(ObjectCreate(0, name, OBJ_RECTANGLE, 0, tStart, pLo, tEnd, pHi))
        {
         ObjectSetInteger(0, name, OBJPROP_COLOR, col);
         ObjectSetInteger(0, name, OBJPROP_FILL, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
        }
     }

   datetime ta = (g_dayStart > 0) ? g_dayStart : iTime(_Symbol, _Period, 100);
   datetime tb = (datetime)(tStart + widthSec);
   for(int i = 0; i < ArraySize(g_levels); i++)
      DrawLevel(i, ta, tb);
  }

void DrawLevel(const int i, const datetime ta, const datetime tb)
  {
   double p    = g_levels[i].price;
   int    t    = g_levels[i].type;
   string name = PFX_LEVEL + IntegerToString(i);
   if(!ObjectCreate(0, name, OBJ_TREND, 0, ta, p, tb, p))
      return;

   color           col = clrDarkOrange;
   ENUM_LINE_STYLE st  = STYLE_DASH;
   int             w   = 1;
   if(t == LVL_POC)
     {
      col = clrGold;
      st  = STYLE_SOLID;
      w   = 2;
     }
   else
      if(t == LVL_VAH || t == LVL_VAL)
        {
         col = clrSteelBlue;
         st  = STYLE_DOT;
        }
      else
         if(t == LVL_PDH)
           {
            col = clrTomato;
            st  = STYLE_DASHDOT;
           }
         else
            if(t == LVL_PDL)
              {
               col = clrMediumSeaGreen;
               st  = STYLE_DASHDOT;
              }
   ObjectSetInteger(0, name, OBJPROP_COLOR, col);
   ObjectSetInteger(0, name, OBJPROP_STYLE, st);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, w);
   ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, LevelText(t) + " " + DoubleToString(p, _Digits));

   string txt = name + "_T";
   if(ObjectCreate(0, txt, OBJ_TEXT, 0, tb, p))
     {
      ObjectSetString(0, txt, OBJPROP_TEXT, LevelText(t) + " " + DoubleToString(p, _Digits));
      ObjectSetInteger(0, txt, OBJPROP_COLOR, col);
      ObjectSetInteger(0, txt, OBJPROP_FONTSIZE, 7);
      ObjectSetInteger(0, txt, OBJPROP_ANCHOR, ANCHOR_LEFT);
      ObjectSetInteger(0, txt, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, txt, OBJPROP_HIDDEN, true);
     }
  }

//--- bubble = bar with unusual activity; green = net buying, red = net selling, size = volume ratio
void DrawBubble(const datetime t, const double price, const double delta, const double volRatio)
  {
   if(InpMaxBubbles <= 0 || volRatio < InpBubbleMinVolRatio)
      return;
   string name = PFX_BUBBLE + IntegerToString((long)t);
   if(ObjectFind(0, name) >= 0)
      return;
   if(StringLen(g_bubbles[g_bubbleHead]) > 0)
      ObjectDelete(0, g_bubbles[g_bubbleHead]);
   if(!ObjectCreate(0, name, OBJ_ARROW, 0, t, price))
      return;
   g_bubbles[g_bubbleHead] = name;
   g_bubbleHead = (g_bubbleHead + 1) % InpMaxBubbles;

   ObjectSetInteger(0, name, OBJPROP_ARROWCODE, 108);   // filled circle
   ObjectSetInteger(0, name, OBJPROP_COLOR, delta >= 0.0 ? clrLimeGreen : clrRed);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, (int)MathMin(5.0, MathMax(1.0, MathRound(volRatio))));
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
   ObjectSetString(0, name, OBJPROP_TOOLTIP,
                   StringFormat("vol x%.2f | delta %+.0f", volRatio, delta));
  }

void DrawSignal(const datetime t, const int dir, const double h, const double l, const double atr, const string text)
  {
   string a  = PFX_SIGNAL + "A" + IntegerToString((long)t);
   string x  = PFX_SIGNAL + "T" + IntegerToString((long)t);
   double py = (dir > 0) ? l - 0.3 * atr : h + 0.3 * atr;
   color  cl = (dir > 0) ? clrDodgerBlue : clrOrangeRed;

   if(ObjectCreate(0, a, OBJ_ARROW, 0, t, py))
     {
      ObjectSetInteger(0, a, OBJPROP_ARROWCODE, dir > 0 ? 233 : 234);
      ObjectSetInteger(0, a, OBJPROP_COLOR, cl);
      ObjectSetInteger(0, a, OBJPROP_WIDTH, 2);
      ObjectSetInteger(0, a, OBJPROP_ANCHOR, dir > 0 ? ANCHOR_TOP : ANCHOR_BOTTOM);
      ObjectSetInteger(0, a, OBJPROP_SELECTABLE, false);
     }
   double ty = (dir > 0) ? py - 0.4 * atr : py + 0.4 * atr;
   if(ObjectCreate(0, x, OBJ_TEXT, 0, t, ty))
     {
      ObjectSetString(0, x, OBJPROP_TEXT, text);
      ObjectSetInteger(0, x, OBJPROP_COLOR, clrWhite);
      ObjectSetInteger(0, x, OBJPROP_FONTSIZE, 8);
      ObjectSetInteger(0, x, OBJPROP_ANCHOR, dir > 0 ? ANCHOR_LEFT_UPPER : ANCHOR_LEFT_LOWER);
      ObjectSetInteger(0, x, OBJPROP_SELECTABLE, false);
     }
  }

void UpdateDashboard()
  {
   string src = "detecting...";
   if(g_flowMode == 1)
      src = "REAL volume + aggressor side";
   if(g_flowMode == 2)
      src = "PROXY: tick count + tick rule (no real volume on this symbol)";

   string s = "OrderFlow Absorption EA v1.10\n";
   s += "Flow source: " + src + "\n";
   s += StringFormat("Last bar: volume %.0f (x%.2f avg) | delta %+.0f (z %+.2f)\n",
                     g_lastVol, g_lastVolRatio, g_lastDelta, g_lastDeltaZ);
   s += StringFormat("POC %s | VAH %s | VAL %s | HVN %d\n",
                     DoubleToString(g_poc, _Digits), DoubleToString(g_vah, _Digits),
                     DoubleToString(g_val, _Digits), g_hvnCount);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   s += StringFormat("Trades today %d%s | open %d | %s\n", TradesToday(),
                     InpMaxTradesPerDay > 0 ? "/" + IntegerToString(InpMaxTradesPerDay) : "",
                     CountMyPositions(), g_status);
   s += StringFormat("Day P/L %+.2f%% (breaker -%.1f%%, fired %d today) | DD from peak %.2f%% (stop at %.1f%%)\n",
                     g_dayStartEquity > 0.0 ? 100.0 * (eq / g_dayStartEquity - 1.0) : 0.0,
                     InpDailyLossPct, g_breakerToday,
                     g_peakEquity > 0.0 ? 100.0 * (1.0 - eq / g_peakEquity) : 0.0, InpMaxDDPct);
   bool trendOn = (InpTrendFilter == TREND_ALWAYS) || (InpTrendFilter == TREND_AFTER_BREAKER && g_recovery);
   s += StringFormat("Trend %s: %s%s\n", EnumToString(InpTrendTF), TrendText(TrendDir()),
                     trendOn ? " | trend filter ON" : "");
   if(g_halted)
      s += "KILL SWITCH ACTIVE: trading stopped\n";
   s += "Last signal: " + g_lastSignal;
   Comment(s);
  }
//+------------------------------------------------------------------+
