//+------------------------------------------------------------------+
//|                                            XAUUSD_P_Structure.mq4 |
//|  XAU/USD three-position system, master spec v1.0 (DEMO ONLY).    |
//|                                                                  |
//|  Built from the user's pre-programming specification, sections   |
//|  1-15 (the message was cut off inside section 15).               |
//|                                                                  |
//|  - Trend: M15 and H1 closing-price swings (HH+HL = BUY,          |
//|    LH+LL = SELL, both timeframes must agree, else WAIT).         |
//|  - Every position has its own structural emergency stop:         |
//|    swing low/high -/+ 0.4 x ATR(14), at most 2 x ATR away.       |
//|  - 1% planned risk for the WHOLE sequence, fixed lots            |
//|    0.04 / 0.08 / 0.10. A stage that does not fit is REJECTED,    |
//|    never shrunk.                                                 |
//|  - Stages: +$1.60 -> stop at entry +$0.25 -> next position.      |
//|    Earlier stops are matched to the newest stop, never loosened. |
//|  - After stage three: +$0.30 for every further $0.60.            |
//|  - Session (broker day): 10% milestone, 20% ceiling, 5% loss     |
//|    cutoff. Newsday is disabled in this version.                  |
//|                                                                  |
//|  Not in the spec, so OFF or absent: trend exit, leftover close   |
//|  (CloseLeftoverWhenP1Gone), trailing before stage three.         |
//|  Runs on DEMO accounts only. Uses its own magic number.          |
//+------------------------------------------------------------------+
#property strict
#property version   "1.00"
#property description "XAU/USD three-position system, master spec v1.0. DEMO ONLY."

input string          _s1 = "===== Structure: closing-price swings (spec 5) =====";
input ENUM_TIMEFRAMES StructTF            = PERIOD_M15;  // Primary structural timeframe
input ENUM_TIMEFRAMES ConfirmTF           = PERIOD_H1;   // Broader confirmation timeframe
input int             ATRPeriod           = 14;          // ATR period (M15)
input double          DisplacementATRMult = 1.0;         // Minimum swing displacement, x M15 ATR (also test 1.5)
input int             LookbackBars        = 300;         // Completed bars scanned for swings
input double          TrendStepATRMult    = 0.0;         // NOT in the spec: highs/lows must differ by at least this x ATR to count as higher/lower. 0 = spec exactly

input string _s2 = "===== Emergency stop, Option B (spec 6) =====";
input double StopBufferATRMult = 0.4;   // Buffer beyond the swing, x ATR
input double MaxStopATRMult    = 2.0;   // Reject if entry-to-stop is more than this x ATR

input string _s3 = "===== Fixed lot sizes (spec 3) =====";
input double Lots1 = 0.04;
input double Lots2 = 0.08;
input double Lots3 = 0.10;

input string _s4 = "===== 1% sequence risk (spec 7) =====";
input double SequenceRiskPercent = 1.0;   // % of the balance at the start of the whole sequence
input double CostPerLotUSD       = 0.0;   // Estimated uncharged commission per lot (0 on MetaQuotes-Demo)
input double SlippageAllowance   = 0.0;   // $ per ounce allowed for slippage at a stop

input string _s5 = "===== Stage triggers and stops (spec 8, 9) =====";
input double TriggerDollars      = 1.60;  // Favourable move that triggers each stage
input double ProtectDollars      = 0.25;  // Stop distance beyond the actual entry
input double TrailTriggerDollars = 0.60;  // After stage three: each further move of this much...
input double TrailStepDollars    = 0.30;  // ...raises all surviving stops by this much

input string _s6 = "===== Session (spec 10-12) =====";
input int    ObservationMinutes      = 30;     // Observe before Position 1 (at start and each new session)
input double ProfitMilestonePercent  = 10.0;   // Recorded only
input double ProfitCeilingPercent    = 20.0;   // Close all and halt the session
input double DailyLossCutoffPercent  = 5.0;    // Close all and halt the session (proposed demo safeguard)
input bool   CloseSequenceAtRollover = false;  // Rollover policy: false = keep managing open positions

input string _s7 = "===== Newsday (spec 13): disabled in this version =====";
input bool   NewsdayEnabled = false;           // Must stay false

input string _s8 = "===== General =====";
input double MaxSpreadDollars        = 0.60;   // Broker execution check
input int    MagicNumber             = 777001; // Different from the other bots (333333, 444444)
input int    SlippagePoints          = 30;
input bool   LogSwings               = true;   // Log every accepted / rejected swing
input bool   CloseLeftoverWhenP1Gone = false;  // NOT in the spec: close an unprotected later position once Position 1 is gone

#define NONE -1

string   gP              = "";
datetime gObserveUntil   = 0;
datetime gBar15          = 0;
datetime gBar1H          = 0;
int      g15Dir          = 0;
int      g1HDir          = 0;
bool     g15Ok           = false;
bool     g1HOk           = false;
double   g15H1 = 0, g15H2 = 0, g15L1 = 0, g15L2 = 0;
double   g1HH1 = 0, g1HH2 = 0, g1HL1 = 0, g1HL2 = 0;
double   gAtr            = 0;
datetime gLastAttemptBar = 0;
datetime gLastFinishBar  = 0;
datetime gLastStageTry   = 0;
datetime gLastOpsScan    = 0;
double   gOps            = 0;
double   gPlanned        = 0;
double   gAllow          = 0;
string   gStatus         = "Starting up";
string   gLastReason     = "";
datetime gLastReasonTime = 0;
datetime gLastTickLocal  = 0;

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
string K(string n)              { return gP + n; }
double GV(string n)             { string k = K(n); return GlobalVariableCheck(k) ? GlobalVariableGet(k) : 0.0; }
void   SV(string n, double v)   { GlobalVariableSet(K(n), v); }
double Dir(int type)            { return (type == OP_BUY) ? 1.0 : -1.0; }
double ClosePx(int type)        { return (type == OP_BUY) ? Bid : Ask; }
bool   MoreProt(int type, double a, double b) { return Dir(type) * (a - b) > Point / 2.0; }
bool   Ours()                   { return OrderSymbol() == Symbol() && OrderMagicNumber() == MagicNumber; }
string StageKey(string p, int st) { return p + IntegerToString(st); }
string DirText(int d)           { return d > 0 ? "UP" : (d < 0 ? "DOWN" : "SIDEWAYS"); }

void Reject(string why)
{
   gStatus = why;
   if (why != gLastReason || TimeCurrent() - gLastReasonTime >= 300)
   {
      Print("P3: ", why);
      gLastReason = why;
      gLastReasonTime = TimeCurrent();
   }
}

//+------------------------------------------------------------------+
int OnInit()
{
   if (!IsDemo() && !IsTesting())
   {
      Alert("XAUUSD_P_Structure is DEMO-ONLY in this version. It will not run on a live account.");
      return INIT_FAILED;
   }
   if (NewsdayEnabled)
   {
      Alert("Newsday execution is disabled in this version. Set NewsdayEnabled = false.");
      return INIT_PARAMETERS_INCORRECT;
   }
   string sym = Symbol();
   StringToUpper(sym);
   if (StringFind(sym, "XAU") < 0 && StringFind(sym, "GOLD") < 0)
   {
      Alert("XAUUSD_P_Structure only runs on a gold chart (XAUUSD). This chart is ", Symbol(), ".");
      return INIT_FAILED;
   }
   if (ATRPeriod < 1 || LookbackBars < 60 || LookbackBars > 400 || DisplacementATRMult < 0 || StopBufferATRMult < 0 ||
       MaxStopATRMult <= 0 || Lots1 <= 0 || Lots2 <= 0 || Lots3 <= 0 || SequenceRiskPercent <= 0 ||
       TriggerDollars <= ProtectDollars || ProtectDollars <= 0 || TrailTriggerDollars <= 0 || TrailStepDollars <= 0 ||
       ProfitMilestonePercent >= ProfitCeilingPercent || DailyLossCutoffPercent < 0 || ObservationMinutes < 0 || TrendStepATRMult < 0)
   {
      Print("P3: invalid inputs. Check lookback (60-400), stage distances (Trigger > Protect > 0) and session percentages.");
      return INIT_PARAMETERS_INCORRECT;
   }

   gP = "P3S_" + IntegerToString(AccountNumber()) + "_" + IntegerToString(MagicNumber) + "_";
   if (IsTesting()) GlobalVariablesDeleteAll(gP);

   gObserveUntil  = TimeCurrent() + ObservationMinutes * 60;
   gLastTickLocal = TimeLocal();
   ReconcileOrders();

   Print("P3: started (DEMO). Struct ", StructTF, " / ", ConfirmTF, ", displacement ", DoubleToString(DisplacementATRMult, 2),
         " x ATR, stop buffer ", DoubleToString(StopBufferATRMult, 2), " x ATR, max stop ", DoubleToString(MaxStopATRMult, 2),
         " x ATR, risk ", DoubleToString(SequenceRiskPercent, 2), "%, trigger $", DoubleToString(TriggerDollars, 2),
         ", protect $", DoubleToString(ProtectDollars, 2), ", trail $", DoubleToString(TrailStepDollars, 2),
         " per $", DoubleToString(TrailTriggerDollars, 2));

   if (!IsTesting()) EventSetTimer(10);
   ShowStatus();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   Comment("");
}

void OnTimer() { ShowStatus(); }

void OnTick()
{
   gLastTickLocal = TimeLocal();
   Run();
   ShowStatus();
}

//+------------------------------------------------------------------+
void Run()
{
   if (!IsTradeAllowed())
   {
      gStatus = "Trading is OFF. Turn on AutoTrading and tick 'Allow live trading'.";
      return;
   }

   RefreshStructure();
   UpdateSession();
   SyncTickets();
   FinishIfDone();

   if (GV("act") <= 0 && CountOurOrders() > 0) ReconcileOrders();

   if (GV("act") > 0)
   {
      ManageSequence();
      FinishIfDone();
      return;
   }
   if (GV("halt") > 0)
   {
      gStatus = "Session halted (profit ceiling or loss cutoff reached). Trading resumes next broker day.";
      return;
   }
   TryStartSequence();
}

//+------------------------------------------------------------------+
//| Structure (spec 5)                                               |
//+------------------------------------------------------------------+
// Swing = completed closing price above (HIGH) or below (LOW) the two
// completed closes before it AND the two completed closes after it. Only
// completed bars are used. Grouping: swings are scanned oldest to newest.
// A swing of the opposite type is accepted only if it is at least minMove
// away from the last accepted swing; a swing of the same type replaces the
// last accepted one only if it is more extreme, otherwise it is rejected.
bool BuildStructure(ENUM_TIMEFRAMES tf, double minMove, double stepMin, string tag, int &dir,
                    double &h1, double &h2, double &l1, double &l2)
{
   dir = 0; h1 = 0; h2 = 0; l1 = 0; l2 = 0;
   if (iBars(Symbol(), tf) < LookbackBars + 6) return false;

   double accP[200];
   int    accY[200];
   int    n = 0;

   for (int s = LookbackBars; s >= 3; s--)
   {
      double c  = iClose(Symbol(), tf, s);
      double a1 = iClose(Symbol(), tf, s + 1);
      double a2 = iClose(Symbol(), tf, s + 2);
      double b1 = iClose(Symbol(), tf, s - 1);
      double b2 = iClose(Symbol(), tf, s - 2);
      int y = 0;
      if (c > a1 && c > a2 && c > b1 && c > b2) y = 1;
      else if (c < a1 && c < a2 && c < b1 && c < b2) y = -1;
      if (y == 0) continue;

      string verdict = "";
      if (n == 0)
      {
         accP[0] = c; accY[0] = y; n = 1;
         verdict = "ACCEPTED (first swing, anchor)";
      }
      else if (accY[n - 1] == y)
      {
         if ((y == 1 && c > accP[n - 1]) || (y == -1 && c < accP[n - 1]))
         {
            accP[n - 1] = c;
            verdict = "ACCEPTED (replaces the weaker same-direction swing)";
         }
         else
            verdict = "REJECTED (not more extreme than the accepted " + (y == 1 ? "high" : "low") + ")";
      }
      else
      {
         double disp = MathAbs(c - accP[n - 1]);
         if (disp >= minMove && n < 200)
         {
            accP[n] = c; accY[n] = y; n++;
            verdict = "ACCEPTED (displacement $" + DoubleToString(disp, 2) + ")";
         }
         else
            verdict = "REJECTED (displacement $" + DoubleToString(disp, 2) + " below the $" + DoubleToString(minMove, 2) + " filter)";
      }
      if (LogSwings && s == 3)
         Print("P3: swing ", tag, " ", (y == 1 ? "HIGH " : "LOW "), TimeToString(iTime(Symbol(), tf, s), TIME_DATE | TIME_MINUTES),
               " at ", DoubleToString(c, 2), " ", verdict);
   }

   int ch = 0, cl = 0;
   for (int i = n - 1; i >= 0; i--)
   {
      if (accY[i] == 1) { if (ch == 0) h1 = accP[i]; else if (ch == 1) h2 = accP[i]; ch++; }
      else              { if (cl == 0) l1 = accP[i]; else if (cl == 1) l2 = accP[i]; cl++; }
   }
   if (ch >= 2 && cl >= 2)
   {
      if (h1 - h2 > stepMin && l1 - l2 > stepMin)      dir = 1;    // higher high AND higher low
      else if (h2 - h1 > stepMin && l2 - l1 > stepMin) dir = -1;   // lower high AND lower low
   }
   return true;
}

void RefreshStructure()
{
   gAtr = iATR(Symbol(), StructTF, ATRPeriod, 1);

   datetime b15 = iTime(Symbol(), StructTF, 0);
   if (b15 != gBar15)
   {
      gBar15 = b15;
      g15Ok = (gAtr > 0) && BuildStructure(StructTF, DisplacementATRMult * gAtr, TrendStepATRMult * gAtr, "M15", g15Dir, g15H1, g15H2, g15L1, g15L2);
      if (!g15Ok) g15Dir = 0;
      Print("P3: structure ", DirText(g15Dir), " on the primary timeframe, ", DirText(g1HDir), " on the confirmation timeframe, ATR $", DoubleToString(gAtr, 2));
   }
   datetime bh = iTime(Symbol(), ConfirmTF, 0);
   if (bh != gBar1H)
   {
      gBar1H = bh;
      g1HOk = (gAtr > 0) && BuildStructure(ConfirmTF, DisplacementATRMult * gAtr, TrendStepATRMult * gAtr, "H1", g1HDir, g1HH1, g1HH2, g1HL1, g1HL2);
      if (!g1HOk) g1HDir = 0;
   }
}

bool TrendEligible(int type)
{
   int ds = (type == OP_BUY) ? 1 : -1;
   return g15Ok && g1HOk && g15Dir == ds && g1HDir == ds;
}

//+------------------------------------------------------------------+
//| Session (spec 10-12)                                             |
//+------------------------------------------------------------------+
void UpdateSession()
{
   datetime day = iTime(Symbol(), PERIOD_D1, 0);
   if ((datetime)GV("sday") != day)
   {
      bool had = GV("sday") > 0;
      SV("sday", (double)day);
      SV("sbase", (double)TimeCurrent());
      SV("sbal", AccountBalance());
      SV("seq", AccountEquity());
      SV("halt", 0);
      SV("mile", 0);
      gOps = 0;
      gLastOpsScan = 0;
      gObserveUntil = TimeCurrent() + ObservationMinutes * 60;
      Print("P3: new session ", TimeToString(day, TIME_DATE), ". Start balance $", DoubleToString(AccountBalance(), 2),
            ", equity $", DoubleToString(AccountEquity(), 2), ". Observing until ", TimeToString(gObserveUntil, TIME_MINUTES), ".");
      if (had && CloseSequenceAtRollover && GV("act") > 0) CloseAllBot("session rollover policy");
   }
   if (GV("halt") > 0) return;

   RefreshOps();
   double perf = AccountEquity() - GV("seq") - gOps;   // equity change this session, deposits and withdrawals removed
   double sb = GV("sbal"), se = GV("seq");

   if (DailyLossCutoffPercent > 0 && se > 0 && perf <= -se * DailyLossCutoffPercent / 100.0)
   {
      CloseAllBot("daily loss cutoff (" + DoubleToString(perf, 2) + ")");
      SV("halt", 1);
      return;
   }
   if (ProfitCeilingPercent > 0 && sb > 0 && perf >= sb * ProfitCeilingPercent / 100.0)
   {
      CloseAllBot("profit ceiling (+" + DoubleToString(perf, 2) + ")");
      SV("halt", 1);
      return;
   }
   if (ProfitMilestonePercent > 0 && GV("mile") <= 0 && sb > 0 && perf >= sb * ProfitMilestonePercent / 100.0)
   {
      SV("mile", 1);
      Print("P3: session milestone reached (+", DoubleToString(perf, 2), "). Continuing only if every rule still allows it.");
   }
}

// Net deposits / withdrawals since the session baseline was taken.
void RefreshOps()
{
   if (TimeCurrent() - gLastOpsScan < 60) return;
   gLastOpsScan = TimeCurrent();
   datetime base = (datetime)GV("sbase");
   double sum = 0;
   int total = OrdersHistoryTotal();
   for (int i = total - 1; i >= 0 && i >= total - 200; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY)) continue;
      int ty = OrderType();
      if ((ty == 6 || ty == 7) && OrderCloseTime() > base) sum += OrderProfit();
   }
   gOps = sum;
}

void CloseAllBot(string why)
{
   Print("P3: closing all bot positions: ", why);
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int ty = OrderType();
      if (ty == OP_BUY || ty == OP_SELL)
      {
         RefreshRates();
         if (!OrderClose(OrderTicket(), OrderLots(), ClosePx(ty), SlippagePoints, clrWhite))
            Print("P3: close failed on ticket ", OrderTicket(), ". Error ", GetLastError());
      }
      else if (!OrderDelete(OrderTicket()))
         Print("P3: could not cancel pending order ", OrderTicket(), ". Error ", GetLastError());
   }
}

//+------------------------------------------------------------------+
//| Starting a sequence (spec 4, 8 stage one)                        |
//+------------------------------------------------------------------+
void TryStartSequence()
{
   if (TimeCurrent() < gObserveUntil)
   {
      gStatus = "Observing the market until " + TimeToString(gObserveUntil, TIME_MINUTES) + " before Position 1.";
      return;
   }
   datetime bar = iTime(Symbol(), StructTF, 0);
   if (bar == gLastAttemptBar) return;        // one attempt per completed primary bar
   if (bar == gLastFinishBar)  return;        // a new sequence needs a new bar after the last one finished
   if (!g15Ok || !g1HOk)
   {
      gStatus = "Not enough price history to read the structure. WAIT.";
      return;
   }
   gLastAttemptBar = bar;

   if (g15Dir == 0 || g1HDir != g15Dir)
   {
      gStatus = "WAIT: primary " + DirText(g15Dir) + ", confirmation " + DirText(g1HDir) + ". Both must agree.";
      return;
   }
   int type = (g15Dir > 0) ? OP_BUY : OP_SELL;
   OpenStage(1, type);
}

//+------------------------------------------------------------------+
//| Entry gates, risk and order (spec 6, 7, 8)                       |
//+------------------------------------------------------------------+
double MinStopDistance()
{
   return MathMax(MarketInfo(Symbol(), MODE_STOPLEVEL), MarketInfo(Symbol(), MODE_FREEZELEVEL)) * Point;
}

// Emergency stop from the newest accepted primary-timeframe swing. Returns 0 and sets why if unusable.
double StructuralStop(int type, double entry, string &why)
{
   double swing = (type == OP_BUY) ? g15L1 : g15H1;
   if (swing <= 0 || gAtr <= 0) { why = "no confirmed structural swing"; return 0; }
   double sl = (type == OP_BUY) ? swing - StopBufferATRMult * gAtr : swing + StopBufferATRMult * gAtr;
   sl = NormalizeDouble(sl, Digits);
   double dist = Dir(type) * (entry - sl);
   if (dist <= 0) { why = "the structural stop is on the wrong side of price"; return 0; }
   if (Dir(type) * (ClosePx(type) - sl) < MinStopDistance()) { why = "the structural stop is closer than the broker allows"; return 0; }
   if (dist > MaxStopATRMult * gAtr)
   {
      why = "the structural stop is $" + DoubleToString(dist, 2) + " away, over the limit of $" + DoubleToString(MaxStopATRMult * gAtr, 2) + " (" + DoubleToString(MaxStopATRMult, 1) + " x ATR)";
      return 0;
   }
   return sl;
}

// Money lost if a stop executes (0 if the stop is already in profit).
double LossAtStop(int type, double lots, double entry, double sl)
{
   if (sl == 0) return 1e9;                     // unprotected position: unknown loss, block
   double pd = Dir(type) * (entry - sl);
   if (pd <= 0) return 0;
   double ts = MarketInfo(Symbol(), MODE_TICKSIZE), tv = MarketInfo(Symbol(), MODE_TICKVALUE);
   if (ts <= 0 || tv <= 0) return 1e9;
   return pd / ts * tv * lots;
}

// Conservative combined planned risk for the sequence (spec 7). Positive P/L counts as zero.
double PlannedRisk(int type, double lots, double entry, double sl, string &detail)
{
   double ozPerLot = MarketInfo(Symbol(), MODE_LOTSIZE);
   double realized = MathMax(0.0, -GV("real"));
   double openLoss = 0, slip = 0;
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(StageKey("t", st));
      if (t <= 0 || !OrderSelect(t, SELECT_BY_TICKET) || OrderCloseTime() != 0) continue;
      openLoss += LossAtStop(OrderType(), OrderLots(), OrderOpenPrice(), OrderStopLoss());
      slip     += OrderLots() * ozPerLot * SlippageAllowance;
   }
   double prop = LossAtStop(type, lots, entry, sl);
   double cost = lots * CostPerLotUSD + lots * ozPerLot * SlippageAllowance + slip;
   detail = "realized losses $" + DoubleToString(realized, 2) + " + open positions at their stops $" + DoubleToString(openLoss, 2) +
            " + this position $" + DoubleToString(prop, 2) + " + costs $" + DoubleToString(cost, 2);
   return realized + openLoss + prop + cost;
}

bool OpenStage(int stage, int type)
{
   string nm  = "Position " + IntegerToString(stage);
   double lots = (stage == 1) ? Lots1 : (stage == 2) ? Lots2 : Lots3;

   double step = MarketInfo(Symbol(), MODE_LOTSTEP);
   if (step <= 0 || lots < MarketInfo(Symbol(), MODE_MINLOT) - 1e-9 || lots > MarketInfo(Symbol(), MODE_MAXLOT) + 1e-9 ||
       MathAbs(MathRound(lots / step) * step - lots) > 1e-9)
   {
      Reject(nm + " rejected: " + DoubleToString(lots, 2) + " lots is not an allowed size at this broker. Size not changed.");
      return false;
   }
   RefreshRates();
   if (Ask - Bid > MaxSpreadDollars)
   {
      Reject(nm + " rejected: spread $" + DoubleToString(Ask - Bid, 2) + " is above $" + DoubleToString(MaxSpreadDollars, 2) + ".");
      return false;
   }
   double entry = (type == OP_BUY) ? Ask : Bid;
   string why = "";
   double sl = StructuralStop(type, entry, why);
   if (sl == 0) { Reject(nm + " rejected: " + why + "."); return false; }

   double allow = (stage == 1) ? AccountBalance() * SequenceRiskPercent / 100.0 : GV("allow");
   string det = "";
   double planned = PlannedRisk(type, lots, entry, sl, det);
   gPlanned = planned;
   gAllow   = allow;
   if (planned > allow)
   {
      Reject(nm + " rejected by the " + DoubleToString(SequenceRiskPercent, 1) + "% risk gate: planned $" + DoubleToString(planned, 2) +
             " > allowed $" + DoubleToString(allow, 2) + " (" + det + "). Lot size not changed.");
      return false;
   }
   ResetLastError();
   double fm = AccountFreeMarginCheck(Symbol(), type, lots);
   if (fm <= 0 || GetLastError() == ERR_NOT_ENOUGH_MONEY)
   {
      Reject(nm + " rejected: not enough free margin for " + DoubleToString(lots, 2) + " lots.");
      return false;
   }

   int ticket = OrderSend(Symbol(), type, lots, entry, SlippagePoints, sl, 0, "P3S" + IntegerToString(stage), MagicNumber, 0,
                          type == OP_BUY ? clrBlue : clrRed);
   if (ticket < 0)
   {
      Reject(nm + " rejected by the broker (a stop is required with the order). Error " + IntegerToString(GetLastError()) + ".");
      return false;
   }

   // Verify the actual order: lot size, fill and stop.
   if (!OrderSelect(ticket, SELECT_BY_TICKET) || OrderCloseTime() != 0)
   {
      Reject(nm + " could not be read back from the broker after sending.");
      return false;
   }
   if (OrderStopLoss() == 0 || MathAbs(OrderStopLoss() - sl) > 2 * Point)
   {
      if (!OrderModify(ticket, OrderOpenPrice(), sl, 0, 0, clrGreen))
      {
         Print("P3: ", nm, " has no confirmed stop. Closing it now. Error ", GetLastError());
         CloseTicket(ticket);
         return false;
      }
   }
   if (OrderSelect(ticket, SELECT_BY_TICKET))
      Print("P3: opened ", nm, " ", (type == OP_BUY ? "BUY " : "SELL "), DoubleToString(OrderLots(), 2), " at ", DoubleToString(OrderOpenPrice(), Digits),
            " (intended ", DoubleToString(entry, Digits), "), emergency stop ", DoubleToString(OrderStopLoss(), Digits),
            ", planned risk $", DoubleToString(planned, 2), " of $", DoubleToString(allow, 2), ".");

   if (stage == 1)
   {
      SV("act", 1);
      SV("dir", type);
      SV("sid", (double)TimeCurrent());
      SV("startbal", AccountBalance());
      SV("allow", allow);
      SV("real", 0);
      SV("tbase", 0); SV("tref", 0); SV("tsteps", 0);
      for (int k = 1; k <= 3; k++) { SV(StageKey("t", k), 0); SV(StageKey("o", k), 0); }
   }
   SV(StageKey("t", stage), ticket);
   SV(StageKey("o", stage), 1);
   gStatus = "Opened " + nm + ".";
   return true;
}

bool CloseTicket(int t)
{
   if (!OrderSelect(t, SELECT_BY_TICKET) || OrderCloseTime() != 0) return false;
   RefreshRates();
   if (!OrderClose(t, OrderLots(), ClosePx(OrderType()), SlippagePoints, clrWhite))
   {
      Print("P3: close failed on ticket ", t, ". Error ", GetLastError());
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Managing the sequence (spec 8, 9, 14)                            |
//+------------------------------------------------------------------+
double EntryOf(int t) { return OrderSelect(t, SELECT_BY_TICKET) ? OrderOpenPrice() : 0; }
double StopOf(int t)  { return OrderSelect(t, SELECT_BY_TICKET) ? OrderStopLoss()  : 0; }

// Favourable movement beyond the actual fill, on the closing-side price.
double Fav(int t, int type)
{
   if (!OrderSelect(t, SELECT_BY_TICKET)) return 0;
   RefreshRates();
   return Dir(type) * (ClosePx(type) - OrderOpenPrice());
}

// Stop at or beyond entry + ProtectDollars in the favourable direction.
bool Prot(int t)
{
   if (!OrderSelect(t, SELECT_BY_TICKET) || OrderCloseTime() != 0) return false;
   int ty = OrderType();
   double sl = OrderStopLoss();
   if (sl == 0) return false;
   double need = OrderOpenPrice() + Dir(ty) * ProtectDollars;
   return Dir(ty) * (sl - need) > -Point / 2.0;
}

// Move a stop to newSL. Never loosens. Returns true if the stop is at or beyond newSL afterwards.
bool MoveStop(int t, double newSL)
{
   if (!OrderSelect(t, SELECT_BY_TICKET) || OrderCloseTime() != 0) return false;
   int ty = OrderType();
   newSL = NormalizeDouble(newSL, Digits);
   double cur = OrderStopLoss();
   if (cur != 0 && !MoreProt(ty, newSL, cur)) return Dir(ty) * (cur - newSL) > -Point / 2.0;

   RefreshRates();
   double mkt = ClosePx(ty);
   if (Dir(ty) * (mkt - newSL) < MinStopDistance())
   {
      Reject("Stop modification on ticket " + IntegerToString(t) + " waits: the new stop would be closer than the broker allows.");
      return false;
   }
   double freeze = MarketInfo(Symbol(), MODE_FREEZELEVEL) * Point;
   if (cur != 0 && freeze > 0 && MathAbs(mkt - cur) <= freeze)
   {
      Reject("Stop modification on ticket " + IntegerToString(t) + " waits: price is inside the broker's freeze level.");
      return false;
   }
   if (!OrderModify(t, OrderOpenPrice(), newSL, OrderTakeProfit(), 0, clrGreen))
   {
      Reject("Stop modification failed on ticket " + IntegerToString(t) + ". Error " + IntegerToString(GetLastError()) + ". Not counted as done.");
      return false;
   }
   if (!OrderSelect(t, SELECT_BY_TICKET)) return false;
   return Dir(ty) * (OrderStopLoss() - newSL) > -Point / 2.0;
}

// Earlier positions take the exact stop price of the newest protected one.
void AlignStops(int type, int t1, int t2, int t3)
{
   if (t1 > 0 && t2 > 0 && Prot(t2))
   {
      double s2 = StopOf(t2);
      if (MoreProt(type, s2, StopOf(t1))) MoveStop(t1, s2);
   }
   if (t3 > 0 && Prot(t3))
   {
      double s3 = StopOf(t3);
      if (t1 > 0 && MoreProt(type, s3, StopOf(t1))) MoveStop(t1, s3);
      if (t2 > 0 && MoreProt(type, s3, StopOf(t2))) MoveStop(t2, s3);
   }
}

bool StageThreeComplete(int type, int t1, int t2, int t3)
{
   if (t3 <= 0 || !Prot(t3)) return false;
   double s3 = StopOf(t3);
   if (t1 > 0 && Dir(type) * (StopOf(t1) - s3) < -Point / 2.0) return false;
   if (t2 > 0 && Dir(type) * (StopOf(t2) - s3) < -Point / 2.0) return false;
   return true;
}

void ManageSequence()
{
   int  type = (int)GV("dir");
   int  t1 = (int)GV("t1"), t2 = (int)GV("t2"), t3 = (int)GV("t3");
   bool halted = GV("halt") > 0;

   // Profit stops: each position when it reaches its own trigger.
   if (t1 > 0 && !Prot(t1) && Fav(t1, type) >= TriggerDollars) MoveStop(t1, EntryOf(t1) + Dir(type) * ProtectDollars);
   if (t2 > 0 && !Prot(t2) && Fav(t2, type) >= TriggerDollars) MoveStop(t2, EntryOf(t2) + Dir(type) * ProtectDollars);
   if (t3 > 0 && !Prot(t3) && Fav(t3, type) >= TriggerDollars) MoveStop(t3, EntryOf(t3) + Dir(type) * ProtectDollars);
   AlignStops(type, t1, t2, t3);

   // Trailing starts only once stage-three protection is complete.
   if (GV("tref") <= 0 && StageThreeComplete(type, t1, t2, t3))
   {
      SV("tref", ClosePx(type));
      SV("tbase", StopOf(t3));
      SV("tsteps", 0);
      Print("P3: stage-three protection complete. Trailing reference ", DoubleToString(ClosePx(type), Digits),
            ", shared stop ", DoubleToString(StopOf(t3), Digits), ".");
   }
   if (GV("tref") > 0) Trail(type, t1, t2, t3);

   // Optional, not in the spec: close an unprotected later position once Position 1 is gone.
   if (CloseLeftoverWhenP1Gone && t1 == 0 && GV("o1") > 0)
   {
      if (t2 > 0 && !Prot(t2)) CloseTicket(t2);
      if (t3 > 0 && !Prot(t3)) CloseTicket(t3);
   }

   // Next stages: only while no earlier stage has been lost and the session is not halted.
   if (halted) return;
   if (TimeCurrent() < gLastStageTry + 10) return;

   bool p1Ready = (t1 > 0 && Prot(t1));
   if (GV("o2") <= 0 && p1Ready)
   {
      if (!TrendEligible(type)) { gStatus = "Position 2 waits: the trend is no longer confirmed."; return; }
      gLastStageTry = TimeCurrent();
      OpenStage(2, type);
      return;
   }
   bool p2Done = (t1 > 0 && t2 > 0 && Prot(t2) && Dir(type) * (StopOf(t1) - StopOf(t2)) > -Point / 2.0);
   if (GV("o3") <= 0 && GV("o2") > 0 && p2Done)
   {
      if (!TrendEligible(type)) { gStatus = "Position 3 waits: the trend is no longer confirmed."; return; }
      gLastStageTry = TimeCurrent();
      OpenStage(3, type);
   }
}

// $TrailStepDollars for every completed $TrailTriggerDollars since the reference. Cumulative, never loosened.
void Trail(int type, int t1, int t2, int t3)
{
   double ref  = GV("tref"), base = GV("tbase");
   int    done = (int)GV("tsteps");
   RefreshRates();
   int n = (int)MathFloor(Dir(type) * (ClosePx(type) - ref) / TrailTriggerDollars + 1e-9);
   if (n <= done) return;

   double target = base + Dir(type) * TrailStepDollars * n;
   bool ok = true;
   int ts[3];
   ts[0] = t1; ts[1] = t2; ts[2] = t3;
   for (int i = 0; i < 3; i++)
   {
      if (ts[i] <= 0) continue;
      if (MoreProt(type, target, StopOf(ts[i])) && !MoveStop(ts[i], target)) ok = false;
   }
   if (ok)
   {
      SV("tsteps", n);
      Print("P3: trailing step ", n, " complete. Stops at ", DoubleToString(target, Digits), ".");
   }
}

//+------------------------------------------------------------------+
//| Ticket bookkeeping                                               |
//+------------------------------------------------------------------+
void SyncTickets()
{
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(StageKey("t", st));
      if (t <= 0) continue;
      if (OrderSelect(t, SELECT_BY_TICKET) && OrderCloseTime() == 0) continue;   // still open

      double pnl = 0;
      if (OrderSelect(t, SELECT_BY_TICKET) && OrderCloseTime() > 0)
      {
         pnl = OrderProfit() + OrderSwap() + OrderCommission();
         Print("P3: Position ", st, " closed at ", DoubleToString(OrderClosePrice(), Digits), ", P/L $", DoubleToString(pnl, 2), ".");
      }
      else
         Print("P3: WARNING ticket ", t, " not found in open orders or history. Counted as closed with $0.");
      SV("real", GV("real") + pnl);
      SV(StageKey("t", st), 0);
   }
}

void FinishIfDone()
{
   if (GV("act") <= 0) return;
   if (GV("t1") > 0 || GV("t2") > 0 || GV("t3") > 0) return;
   Print("P3: sequence FINISHED. Realized net $", DoubleToString(GV("real"), 2), ". A new sequence needs a new trend confirmation.");
   SV("act", 0);
   SV("dir", 0); SV("startbal", 0); SV("allow", 0); SV("real", 0);
   SV("tbase", 0); SV("tref", 0); SV("tsteps", 0);
   for (int k = 1; k <= 3; k++) { SV(StageKey("t", k), 0); SV(StageKey("o", k), 0); }
   gLastFinishBar = iTime(Symbol(), StructTF, 0);
}

int CountOurOrders()
{
   int c = 0;
   for (int i = OrdersTotal() - 1; i >= 0; i--)
      if (OrderSelect(i, SELECT_BY_POS, MODE_TRADES) && Ours()) c++;
   return c;
}

// Rebuild the sequence from open orders if the saved state is missing (restart, cleared globals).
void ReconcileOrders()
{
   if (CountOurOrders() == 0) return;
   if (GV("act") > 0) return;

   int hi = 0, type = NONE;
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int ty = OrderType();
      if (ty != OP_BUY && ty != OP_SELL) continue;
      string c = OrderComment();
      int st = 0;
      if (StringFind(c, "P3S1") == 0) st = 1;
      else if (StringFind(c, "P3S2") == 0) st = 2;
      else if (StringFind(c, "P3S3") == 0) st = 3;
      if (st == 0) continue;
      type = ty;
      SV(StageKey("t", st), OrderTicket());
      for (int k = 1; k <= st; k++) SV(StageKey("o", k), 1);
      hi = MathMax(hi, st);
   }
   if (type == NONE) return;
   SV("act", 1);
   SV("dir", type);
   SV("startbal", AccountBalance());
   SV("allow", AccountBalance() * SequenceRiskPercent / 100.0);
   Print("P3: RECONSTRUCTED a sequence from open orders (highest stage ", hi, "). The 1% reference is the current balance.");
}

//+------------------------------------------------------------------+
//| Panel                                                            |
//+------------------------------------------------------------------+
void ShowStatus()
{
   if (IsTesting() && !IsVisualMode()) return;

   string seq = "none";
   if (GV("act") > 0)
      seq = ((int)GV("dir") == OP_BUY ? "BUY" : "SELL") + " | P1 " + (GV("t1") > 0 ? "open" : (GV("o1") > 0 ? "closed" : "-")) +
            " | P2 " + (GV("t2") > 0 ? "open" : (GV("o2") > 0 ? "closed" : "-")) +
            " | P3 " + (GV("t3") > 0 ? "open" : (GV("o3") > 0 ? "closed" : "-")) +
            (GV("tref") > 0 ? " | trailing step " + IntegerToString((int)GV("tsteps")) : "");

   double perf = AccountEquity() - GV("seq") - gOps;
   Comment("XAUUSD P structure EA v1.00  |  DEMO ONLY\n",
           "AutoTrading: ", (IsTradeAllowed() ? "ON" : "OFF"), "   Server time ", TimeToString(TimeCurrent(), TIME_MINUTES), "\n",
           "Trend: primary ", DirText(g15Dir), ", confirmation ", DirText(g1HDir), "   ATR $", DoubleToString(gAtr, 2), "\n",
           "Spread: $", DoubleToString(Ask - Bid, 2), "  (max $", DoubleToString(MaxSpreadDollars, 2), ")\n",
           "Session: $", DoubleToString(perf, 2), "  (milestone +", DoubleToString(ProfitMilestonePercent, 0), "%, ceiling +", DoubleToString(ProfitCeilingPercent, 0),
           "%, cutoff -", DoubleToString(DailyLossCutoffPercent, 0), "%)", (GV("halt") > 0 ? "  HALTED" : ""), "\n",
           "Sequence: ", seq, "\n",
           "Last risk check: planned $", DoubleToString(gPlanned, 2), " of allowed $", DoubleToString(gAllow, 2), "\n",
           "Status: ", gStatus);
}
//+------------------------------------------------------------------+
