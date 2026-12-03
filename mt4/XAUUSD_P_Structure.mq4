//+------------------------------------------------------------------+
//|                                            XAUUSD_P_Structure.mq4 |
//|  XAU/USD three-position system. MASTER SPEC v1.0 (all sections). |
//|  DEMO ONLY. Starts TRADE-DISABLED (SimulationMode = true).       |
//|                                                                  |
//|  Layers, top to bottom:                                          |
//|   1. State machine (16 states, spec 18). The state is re-derived |
//|      every tick from VERIFIED broker facts, never assumed.       |
//|   2. Rules: structure (5), emergency stop (6), 1% risk (7),      |
//|      stages and trailing (8, 9), session (10-12), errors (16-19).|
//|   3. Broker layer: real orders OR a paper ledger (SimulationMode)|
//|      behind the same functions, so the rules run unchanged.      |
//|   4. Audit: Journal lines, events CSV and trades CSV (spec 22).  |
//|                                                                  |
//|  All XAU/USD distances ($1.60, $0.25, $0.30, $0.60) are PRICE    |
//|  movements. Money is always computed from the broker's tick size |
//|  and tick value, never from an assumed contract size (spec 15).  |
//+------------------------------------------------------------------+
#property strict
#property version   "2.00"
#property description "XAU/USD three-position system, master spec v1.0. DEMO ONLY. Starts trade-disabled."

enum BotState
{
   ST_INITIALIZE = 0, ST_OBSERVE = 1, ST_WAIT_FOR_TREND = 2, ST_P1_ELIGIBILITY = 3, ST_P1_ACTIVE = 4,
   ST_P1_PROTECTED = 5, ST_P2_ELIGIBILITY = 6, ST_P2_ACTIVE = 7, ST_P2_PROTECTED = 8, ST_P3_ELIGIBILITY = 9,
   ST_P3_ACTIVE = 10, ST_P3_PROTECTED = 11, ST_TRAILING_ONLY = 12, ST_SEQUENCE_FINISHED = 13,
   ST_SESSION_HALTED = 14, ST_EXECUTION_ERROR = 15
};

input string _m0 = "===== Mode (spec 24: start trade-disabled) =====";
input bool   SimulationMode            = true;   // TRUE = trade-disabled: NO orders are ever sent. Paper positions only
input bool   PushNotifications         = true;   // Also send operator notices to the phone (needs a MetaQuotes ID in MT4)
input bool   AcknowledgeErrorAndResume = false;  // Set true once to clear a saved EXECUTION_ERROR after you checked the account
input bool   RunSelfTests              = true;   // Rule arithmetic self-tests at start (Journal: SELFTEST PASS / FAIL)
input bool   WriteCsvLogs              = true;   // Events and trades CSV files in MQL4\Files

input string          _s1 = "===== Structure: closing-price swings (spec 5) =====";
input ENUM_TIMEFRAMES StructTF            = PERIOD_M15;  // Primary structural timeframe
input ENUM_TIMEFRAMES ConfirmTF           = PERIOD_H1;   // Broader confirmation timeframe
input int             ATRPeriod           = 14;
input double          DisplacementATRMult = 1.0;         // Minimum swing displacement, x M15 ATR (also test 1.5)
input int             LookbackBars        = 300;         // Completed bars scanned for swings (60-400)
input double          TrendStepATRMult    = 0.0;         // NOT in the spec: highs/lows must differ by this x ATR. 0 = spec exactly

input string _s2 = "===== Emergency stop, Option B (spec 6) =====";
input double StopBufferATRMult = 0.4;
input double MaxStopATRMult    = 2.0;

input string _s3 = "===== Fixed lot sizes (spec 3) =====";
input double Lots1 = 0.04;
input double Lots2 = 0.08;
input double Lots3 = 0.10;

input string _s4 = "===== 1% sequence risk (spec 7) =====";
input double SequenceRiskPercent = 1.0;
input double CostPerLotUSD       = 0.0;   // Estimated commission per lot, round trip (0 on MetaQuotes-Demo)
input double SlippageAllowance   = 0.0;   // Price allowance per ounce for slippage at a stop

input string _s5 = "===== Stage triggers and stops (spec 8, 9) - XAU/USD PRICE movements =====";
input double TriggerDollars      = 1.60;
input double ProtectDollars      = 0.25;
input double TrailTriggerDollars = 0.60;  // Research setting; test 1.20 as well
input double TrailStepDollars    = 0.30;

input string _s6 = "===== Session (spec 10-12) =====";
input int    ObservationMinutes      = 30;
input double ProfitMilestonePercent  = 10.0;
input double ProfitCeilingPercent    = 20.0;
input double DailyLossCutoffPercent  = 5.0;    // Proposed demo safeguard
input bool   CloseSequenceAtRollover = false;

input string _s7 = "===== Newsday (spec 13): disabled in this version =====";
input bool   NewsdayEnabled = false;

input string _s8 = "===== Safety (spec 17, 19, 20) =====";
input double MaxSpreadDollars  = 0.60;   // Execution check (not given in the spec: research setting)
input int    StaleQuoteSeconds = 120;    // A longer gap between ticks needs 3 fresh ticks before trading resumes
input int    MaxModifyFailures = 5;      // Consecutive failed stop modifications before EXECUTION_ERROR
input int    MagicNumber       = 777001;
input int    SlippagePoints    = 30;
input bool   LogSwings         = true;
input bool   CloseLeftoverWhenP1Gone = false;   // NOT in the spec: close an unprotected later position once Position 1 is gone

#define NONE -1

struct PosInfo
{
   int      ticket;
   int      type;
   double   lots;
   double   open;
   double   sl;
   bool     closed;
   double   closePx;
   double   gross;
   double   commission;
   double   swap;
   double   pnl;
   datetime openT;
   datetime closeT;
   string   comment;
};

string   gP              = "";
bool     gSim            = true;
int      gState          = ST_INITIALIZE;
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
datetime gRejectBar      = 0;
datetime gLastFinishBar  = 0;
datetime gLastStageTry   = 0;
datetime gLastOpsScan    = 0;
datetime gLastRecon      = 0;
datetime gLastErrProc    = 0;
datetime gLastTickLocal  = 0;
datetime gLastNotifyT    = 0;
string   gLastNotifyMsg  = "";
int      gFreshTicks     = 100;
int      gModFails       = 0;
int      gTransientLogged = -1;
double   gOps            = 0;
double   gPlanned        = 0;
double   gAllow          = 0;
string   gStatus         = "Starting up";
string   gLastReason     = "";
datetime gLastReasonTime = 0;

//+------------------------------------------------------------------+
//| Small helpers                                                    |
//+------------------------------------------------------------------+
string K(string n)              { return gP + n; }
double GV(string n)             { string k = K(n); return GlobalVariableCheck(k) ? GlobalVariableGet(k) : 0.0; }
void   SV(string n, double v)   { GlobalVariableSet(K(n), v); }
string SK(string base, int st)  { return base + IntegerToString(st); }
double Dir(int type)            { return (type == OP_BUY) ? 1.0 : -1.0; }
double ClosePx(int type)        { return (type == OP_BUY) ? Bid : Ask; }
bool   MoreProt(int type, double a, double b) { return Dir(type) * (a - b) > Point / 2.0; }
bool   Ours()                   { return OrderSymbol() == Symbol() && OrderMagicNumber() == MagicNumber; }
string DirText(int d)           { return d > 0 ? "UP" : (d < 0 ? "DOWN" : "SIDEWAYS"); }
string ModeText()               { return gSim ? "SIM" : (IsTesting() ? "TEST" : "DEMO"); }
double TickSize()               { return MarketInfo(Symbol(), MODE_TICKSIZE); }
double TickValue()              { return MarketInfo(Symbol(), MODE_TICKVALUE); }
double ContractSize()           { return MarketInfo(Symbol(), MODE_LOTSIZE); }
double MinStopDist()            { return MathMax(MarketInfo(Symbol(), MODE_STOPLEVEL), MarketInfo(Symbol(), MODE_FREEZELEVEL)) * Point; }
string Clean(string s)          { StringReplace(s, ",", ";"); StringReplace(s, "\n", " "); return s; }

// Numeric fingerprint of the chart symbol, saved with each sequence so a different symbol can never inherit it.
double SymHash()
{
   string s = Symbol();
   double h = 0;
   for (int i = 0; i < StringLen(s); i++) h += StringGetChar(s, i) * (i + 1);
   return h;
}

string StateName(int s)
{
   switch (s)
   {
      case ST_INITIALIZE:        return "0 INITIALIZE";
      case ST_OBSERVE:           return "1 OBSERVE";
      case ST_WAIT_FOR_TREND:    return "2 WAIT_FOR_TREND";
      case ST_P1_ELIGIBILITY:    return "3 P1_ELIGIBILITY";
      case ST_P1_ACTIVE:         return "4 P1_ACTIVE";
      case ST_P1_PROTECTED:      return "5 P1_PROTECTED";
      case ST_P2_ELIGIBILITY:    return "6 P2_ELIGIBILITY";
      case ST_P2_ACTIVE:         return "7 P2_ACTIVE";
      case ST_P2_PROTECTED:      return "8 P2_PROTECTED";
      case ST_P3_ELIGIBILITY:    return "9 P3_ELIGIBILITY";
      case ST_P3_ACTIVE:         return "10 P3_ACTIVE";
      case ST_P3_PROTECTED:      return "11 P3_PROTECTED";
      case ST_TRAILING_ONLY:     return "12 TRAILING_ONLY";
      case ST_SEQUENCE_FINISHED: return "13 SEQUENCE_FINISHED";
      case ST_SESSION_HALTED:    return "14 SESSION_HALTED";
      case ST_EXECUTION_ERROR:   return "15 EXECUTION_ERROR";
   }
   return "?";
}

//+------------------------------------------------------------------+
//| Pure rule arithmetic (unit-tested by the self-tests below)       |
//+------------------------------------------------------------------+
double TriggerPrice(int type, double entry, double trig)              { return entry + Dir(type) * trig; }
double ProfitStopPrice(int type, double entry, double protect)        { return entry + Dir(type) * protect; }
double EmergencyStopPrice(int type, double swing, double atr, double mult) { return (type == OP_BUY) ? swing - mult * atr : swing + mult * atr; }
int    TrailStepsDone(int type, double ref, double px, double trig)   { return (int)MathFloor(Dir(type) * (px - ref) / trig + 1e-9); }
double TrailTargetPrice(int type, double base, int n, double step)    { return base + Dir(type) * step * n; }
double MoneyForMove(double priceMove, double lots, double tickSize, double tickValue) { return priceMove / tickSize * tickValue * lots; }
double RiskAllowanceMoney(double balance, double pct)                 { return balance * pct / 100.0; }
bool   RiskGatePasses(double planned, double allow)                   { return planned <= allow + 1e-9; }

// Swing = completed close above (HIGH) or below (LOW) the two closes before and the two after it.
// Grouping: scan oldest to newest. An opposite-type swing is accepted only if it is at least minMove from the
// last accepted swing. A same-type swing replaces the last accepted one only if more extreme, else is rejected.
// cl[s] = close at shift s (s = 1 is the newest completed bar). Needs cl to hold lookback + 3 values.
bool GroupSwings(double &cl[], int lookback, double minMove, double stepMin, ENUM_TIMEFRAMES tf, bool doLog, string tag,
                 int &dir, double &h1, double &h2, double &l1, double &l2)
{
   dir = 0; h1 = 0; h2 = 0; l1 = 0; l2 = 0;
   double accP[200];
   int    accY[200];
   int    n = 0;

   for (int s = lookback; s >= 3; s--)
   {
      double c  = cl[s];
      double a1 = cl[s + 1];
      double a2 = cl[s + 2];
      double b1 = cl[s - 1];
      double b2 = cl[s - 2];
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
            verdict = "ACCEPTED (displacement " + DoubleToString(disp, 2) + ")";
         }
         else
            verdict = "REJECTED (displacement " + DoubleToString(disp, 2) + " below the " + DoubleToString(minMove, 2) + " filter)";
      }
      if (doLog && s == 3)
         Print("P3: swing ", tag, " ", (y == 1 ? "HIGH " : "LOW "), TimeToString(iTime(Symbol(), tf, s), TIME_DATE | TIME_MINUTES),
               " at ", DoubleToString(c, 2), " ", verdict);
   }

   int ch = 0, cl2 = 0;
   for (int i = n - 1; i >= 0; i--)
   {
      if (accY[i] == 1) { if (ch == 0) h1 = accP[i]; else if (ch == 1) h2 = accP[i]; ch++; }
      else              { if (cl2 == 0) l1 = accP[i]; else if (cl2 == 1) l2 = accP[i]; cl2++; }
   }
   if (ch >= 2 && cl2 >= 2)
   {
      if (h1 - h2 > stepMin && l1 - l2 > stepMin)      dir = 1;    // higher high AND higher low
      else if (h2 - h1 > stepMin && l2 - l1 > stepMin) dir = -1;   // lower high AND lower low
   }
   return true;
}

bool Near(double a, double b) { return MathAbs(a - b) < 0.000001; }

void BuildTestSeries(double &cl[], int n, double upStep, int upBars, double downStep, int downBars, double start)
{
   double ser[];
   ArrayResize(ser, n + 1);
   int i = 0;
   double px = start;
   ser[i] = px; i++;
   while (i < n)
   {
      for (int k = 0; k < upBars && i < n; k++)   { px += upStep;   ser[i] = px; i++; }
      for (int j = 0; j < downBars && i < n; j++) { px -= downStep; ser[i] = px; i++; }
   }
   ArrayResize(cl, n + 3);
   cl[0] = 0;
   for (int s = 1; s <= n; s++) cl[s] = ser[n - s];
   for (int z = n + 1; z < n + 3; z++) cl[z] = ser[0];
}

bool SelfTestsPass()
{
   int pass = 0, fail = 0;
   // Spec 8 examples (price movements, not account dollars)
   if (Near(TriggerPrice(OP_BUY, 4000.00, 1.60), 4001.60))      pass++; else { fail++; Print("P3: SELFTEST FAIL BUY trigger"); }
   if (Near(ProfitStopPrice(OP_BUY, 4000.00, 0.25), 4000.25))   pass++; else { fail++; Print("P3: SELFTEST FAIL BUY profit stop"); }
   if (Near(TriggerPrice(OP_SELL, 4000.00, 1.60), 3998.40))     pass++; else { fail++; Print("P3: SELFTEST FAIL SELL trigger"); }
   if (Near(ProfitStopPrice(OP_SELL, 4000.00, 0.25), 3999.75))  pass++; else { fail++; Print("P3: SELFTEST FAIL SELL profit stop"); }
   // Spec 6 example: swing low 4000.00, ATR 4.00, buffer 0.4 -> 3998.40
   if (Near(EmergencyStopPrice(OP_BUY, 4000.00, 4.00, 0.4), 3998.40))  pass++; else { fail++; Print("P3: SELFTEST FAIL BUY emergency stop"); }
   if (Near(EmergencyStopPrice(OP_SELL, 4000.00, 4.00, 0.4), 4001.60)) pass++; else { fail++; Print("P3: SELFTEST FAIL SELL emergency stop"); }
   // Spec 9 example: reference 4004.80, step each completed $0.60
   if (TrailStepsDone(OP_BUY, 4004.80, 4005.39, 0.60) == 0) pass++; else { fail++; Print("P3: SELFTEST FAIL trail 4005.39"); }
   if (TrailStepsDone(OP_BUY, 4004.80, 4005.40, 0.60) == 1) pass++; else { fail++; Print("P3: SELFTEST FAIL trail 4005.40"); }
   if (TrailStepsDone(OP_BUY, 4004.80, 4006.00, 0.60) == 2) pass++; else { fail++; Print("P3: SELFTEST FAIL trail 4006.00"); }
   if (TrailStepsDone(OP_BUY, 4004.80, 4006.60, 0.60) == 3) pass++; else { fail++; Print("P3: SELFTEST FAIL trail 4006.60"); }
   if (TrailStepsDone(OP_BUY, 4004.80, 4007.30, 0.60) == 4) pass++; else { fail++; Print("P3: SELFTEST FAIL trail jump 4007.30"); }
   if (TrailStepsDone(OP_SELL, 4004.80, 4004.20, 0.60) == 1) pass++; else { fail++; Print("P3: SELFTEST FAIL SELL trail"); }
   if (Near(TrailTargetPrice(OP_BUY, 4003.95, 3, 0.30), 4004.85))  pass++; else { fail++; Print("P3: SELFTEST FAIL trail target BUY"); }
   if (Near(TrailTargetPrice(OP_SELL, 4003.95, 3, 0.30), 4003.05)) pass++; else { fail++; Print("P3: SELFTEST FAIL trail target SELL"); }
   // Money from tick size / tick value, never an assumed contract size (checked with a typical 0.01 / 1.00 gold spec)
   if (Near(MoneyForMove(1.00, 0.04, 0.01, 1.00), 4.00))  pass++; else { fail++; Print("P3: SELFTEST FAIL money 0.04"); }
   if (Near(MoneyForMove(1.00, 0.08, 0.01, 1.00), 8.00))  pass++; else { fail++; Print("P3: SELFTEST FAIL money 0.08"); }
   if (Near(MoneyForMove(1.00, 0.10, 0.01, 1.00), 10.00)) pass++; else { fail++; Print("P3: SELFTEST FAIL money 0.10"); }
   // Spec 7: 1% of $5,000 is $50; the gate is a hard limit
   if (Near(RiskAllowanceMoney(5000, 1.0), 50.0))  pass++; else { fail++; Print("P3: SELFTEST FAIL allowance"); }
   if (RiskGatePasses(49.99, 50.0) && !RiskGatePasses(50.01, 50.0)) pass++; else { fail++; Print("P3: SELFTEST FAIL risk gate"); }
   // Stops never loosen
   if (!MoreProt(OP_BUY, 4000.25, 4000.50) && MoreProt(OP_BUY, 4000.50, 4000.25) &&
       !MoreProt(OP_SELL, 3999.75, 3999.50) && MoreProt(OP_SELL, 3999.50, 3999.75)) pass++; else { fail++; Print("P3: SELFTEST FAIL never loosen"); }
   // Swing structure on built series (ATR 4.00 => displacement filter 4.00)
   double cl[];
   int d = 0; double h1, h2, l1, l2;
   BuildTestSeries(cl, 73, 4.0, 5, 2.0, 4, 4000.0);   // net +12 per cycle: higher highs and higher lows
   GroupSwings(cl, 60, 4.0, 0.0, PERIOD_M15, false, "T", d, h1, h2, l1, l2);
   if (d == 1) pass++; else { fail++; Print("P3: SELFTEST FAIL staircase up, got ", d); }
   BuildTestSeries(cl, 73, 2.0, 4, 4.0, 5, 4200.0);   // net -12 per cycle: lower highs and lower lows
   GroupSwings(cl, 60, 4.0, 0.0, PERIOD_M15, false, "T", d, h1, h2, l1, l2);
   if (d == -1) pass++; else { fail++; Print("P3: SELFTEST FAIL staircase down, got ", d); }
   BuildTestSeries(cl, 73, 3.0, 4, 3.0, 4, 4000.0);   // equal swings: no trend
   GroupSwings(cl, 60, 4.0, 0.0, PERIOD_M15, false, "T", d, h1, h2, l1, l2);
   if (d == 0) pass++; else { fail++; Print("P3: SELFTEST FAIL range, got ", d); }
   BuildTestSeries(cl, 73, 3.0, 4, 2.95, 4, 4000.0);  // range whose highs and lows creep up 0.20 per cycle
   GroupSwings(cl, 60, 4.0, 0.0, PERIOD_M15, false, "T", d, h1, h2, l1, l2);
   if (d == 1) pass++; else { fail++; Print("P3: SELFTEST FAIL creeping range without step filter, got ", d); }
   GroupSwings(cl, 60, 4.0, 2.0, PERIOD_M15, false, "T", d, h1, h2, l1, l2);
   if (d == 0) pass++; else { fail++; Print("P3: SELFTEST FAIL creeping range with step filter, got ", d); }

   Print("P3: SELFTEST ", (fail == 0 ? "PASS" : "FAIL"), " (", pass, " passed, ", fail, " failed)");
   return fail == 0;
}

//+------------------------------------------------------------------+
//| Operator notices, error state, CSV logs (spec 17, 22)            |
//+------------------------------------------------------------------+
void LogEvent(string kind, int stage, int ticket, double price, double sl, string note)
{
   if (!WriteCsvLogs) return;
   string fn = "P3_" + IntegerToString(AccountNumber()) + "_events.csv";
   int h = FileOpen(fn, FILE_READ | FILE_WRITE | FILE_CSV | FILE_SHARE_READ | FILE_SHARE_WRITE, ',');
   if (h == INVALID_HANDLE) return;
   if (FileSize(h) == 0) FileWrite(h, "time", "mode", "sid", "state", "kind", "stage", "ticket", "price", "sl", "note");
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS), ModeText(), (long)GV("sid"), StateName(gState), kind, stage, ticket,
             DoubleToString(price, Digits), DoubleToString(sl, Digits), Clean(note));
   FileClose(h);
}

void Reject(string why)
{
   gStatus = why;
   if (why != gLastReason || TimeCurrent() - gLastReasonTime >= 300)
   {
      Print("P3: ", why);
      LogEvent("REJECT", 0, 0, Bid, 0, why);
      gLastReason = why;
      gLastReasonTime = TimeCurrent();
   }
}

void Notify(string msg)
{
   Print("P3: OPERATOR NOTICE: ", msg);
   LogEvent("NOTIFY", 0, 0, Bid, 0, msg);
   if (msg == gLastNotifyMsg && TimeCurrent() - gLastNotifyT < 600) return;
   gLastNotifyMsg = msg;
   gLastNotifyT = TimeCurrent();
   Alert("P3: ", msg);
   if (PushNotifications && !IsTesting()) SendNotification("P3: " + StringSubstr(msg, 0, 230));
}

void EnterExecutionError(string why)
{
   if (GV("err") > 0) return;
   SV("err", 1);
   SV("errt", (double)TimeCurrent());
   Print("P3: EXECUTION_ERROR: ", why);
   LogEvent("EXEC_ERROR", 0, 0, Bid, 0, why);
   Notify("EXECUTION ERROR: " + why + ". New entries are suspended until you check the account and acknowledge.");
}

//+------------------------------------------------------------------+
//| Broker specification (spec 15)                                   |
//+------------------------------------------------------------------+
void LogBrokerSpecs()
{
   RefreshRates();
   Print("P3: BROKER SPEC ", Symbol(), ": digits ", Digits, ", point ", DoubleToString(Point, Digits),
         ", tick size ", DoubleToString(TickSize(), Digits), ", tick value ", DoubleToString(TickValue(), 5),
         ", contract size ", DoubleToString(ContractSize(), 2),
         ", min/max/step lot ", DoubleToString(MarketInfo(Symbol(), MODE_MINLOT), 2), "/", DoubleToString(MarketInfo(Symbol(), MODE_MAXLOT), 2),
         "/", DoubleToString(MarketInfo(Symbol(), MODE_LOTSTEP), 2),
         ", margin per lot ", DoubleToString(MarketInfo(Symbol(), MODE_MARGINREQUIRED), 2), ", free margin ", DoubleToString(AccountFreeMargin(), 2),
         ", bid ", DoubleToString(Bid, Digits), ", ask ", DoubleToString(Ask, Digits), ", spread ", DoubleToString(Ask - Bid, 2),
         ", stop level ", DoubleToString(MarketInfo(Symbol(), MODE_STOPLEVEL), 0), " pts (", DoubleToString(MarketInfo(Symbol(), MODE_STOPLEVEL) * Point, 2), ")",
         ", freeze level ", DoubleToString(MarketInfo(Symbol(), MODE_FREEZELEVEL), 0), " pts",
         ", symbol trading ", (MarketInfo(Symbol(), MODE_TRADEALLOWED) != 0 ? "allowed" : "NOT allowed"),
         ", terminal trading ", (IsTradeAllowed() ? "allowed" : "NOT allowed"),
         ", account ", AccountNumber(), " ", AccountCurrency(), " 1:", AccountLeverage());
   if (AccountCurrency() == "USD" && TickSize() > 0 && ContractSize() > 0)
   {
      double expect = ContractSize() * TickSize();
      if (expect > 0 && MathAbs(TickValue() - expect) / expect > 0.01)
         Print("P3: WARNING tick value ", DoubleToString(TickValue(), 5), " differs from contract size x tick size (", DoubleToString(expect, 5),
               "). Money calculations use the broker's tick value.");
   }
   double room = TriggerDollars - ProtectDollars;
   if (MinStopDist() > room)
      Print("P3: WARNING the broker's minimum stop distance ($", DoubleToString(MinStopDist(), 2), ") is larger than the room between the $",
            DoubleToString(TriggerDollars, 2), " trigger and the $", DoubleToString(ProtectDollars, 2), " stop ($", DoubleToString(room, 2),
            "). Each stage will WAIT until price has moved far enough for the stop to be accepted. No number is changed.");
}

bool SpecOk(string &why)
{
   if (Digits <= 0 || Point <= 0)                   { why = "invalid symbol digits or point"; return false; }
   if (TickSize() <= 0 || TickValue() <= 0)         { why = "the broker did not provide tick size or tick value"; return false; }
   if (ContractSize() <= 0)                         { why = "the broker did not provide a contract size"; return false; }
   if (MarketInfo(Symbol(), MODE_TRADEALLOWED) == 0) { why = "trading is not allowed on this symbol right now"; return false; }
   if (!(Bid > 0 && Ask >= Bid))                    { why = "no valid price quote"; return false; }
   return true;
}

bool LotOk(double lots, string &why)
{
   double step = MarketInfo(Symbol(), MODE_LOTSTEP);
   double mn = MarketInfo(Symbol(), MODE_MINLOT), mx = MarketInfo(Symbol(), MODE_MAXLOT);
   if (step <= 0 || lots < mn - 1e-9 || lots > mx + 1e-9 || MathAbs(MathRound(lots / step) * step - lots) > 1e-9)
   {
      why = DoubleToString(lots, 2) + " lots is not an allowed size at this broker (min " + DoubleToString(mn, 2) + ", step " + DoubleToString(step, 2) + ")";
      return false;
   }
   return true;
}

bool DataFresh(string &why)
{
   if (MarketInfo(Symbol(), MODE_TRADEALLOWED) == 0) { why = "the market is closed or restricted for this symbol"; return false; }
   if (!(Bid > 0 && Ask >= Bid))                      { why = "no valid price quote"; return false; }
   if (!IsTesting() && gFreshTicks < 3)               { why = "waiting for fresh price ticks after a data gap"; return false; }
   datetime b = iTime(Symbol(), StructTF, 0);
   if (b <= 0 || TimeCurrent() - b > 2 * PeriodSeconds(StructTF)) { why = "price history is stale or incomplete"; return false; }
   return true;
}

//+------------------------------------------------------------------+
//| Broker layer: real orders or a paper ledger (SimulationMode)     |
//+------------------------------------------------------------------+
string PK(int t, string f) { return gP + "pp" + IntegerToString(t) + "_" + f; }

void ClearPos(PosInfo &p)
{
   p.ticket = 0; p.type = 0; p.lots = 0; p.open = 0; p.sl = 0; p.closed = false; p.closePx = 0;
   p.gross = 0; p.commission = 0; p.swap = 0; p.pnl = 0; p.openT = 0; p.closeT = 0; p.comment = "";
}

bool PaperGet(int t, PosInfo &p)
{
   ClearPos(p);
   if (!GlobalVariableCheck(PK(t, "type"))) return false;
   p.ticket     = t;
   p.type       = (int)GlobalVariableGet(PK(t, "type"));
   p.lots       = GlobalVariableGet(PK(t, "lots"));
   p.open       = GlobalVariableGet(PK(t, "open"));
   p.sl         = GlobalVariableGet(PK(t, "sl"));
   p.closed     = GlobalVariableGet(PK(t, "closed")) > 0;
   p.closePx    = GlobalVariableGet(PK(t, "closepx"));
   p.commission = GlobalVariableGet(PK(t, "comm"));
   p.gross      = GlobalVariableGet(PK(t, "gross"));
   p.swap       = 0;
   p.pnl        = p.gross + p.commission;
   p.openT      = (datetime)GlobalVariableGet(PK(t, "opent"));
   p.closeT     = (datetime)GlobalVariableGet(PK(t, "closet"));
   p.comment    = "P3S" + IntegerToString((int)GlobalVariableGet(PK(t, "stage")));
   return true;
}

bool GetPos(int ticket, PosInfo &p)
{
   ClearPos(p);
   if (ticket <= 0) return false;
   if (gSim) return PaperGet(ticket, p);
   if (!OrderSelect(ticket, SELECT_BY_TICKET)) return false;
   p.ticket     = ticket;
   p.type       = OrderType();
   p.lots       = OrderLots();
   p.open       = OrderOpenPrice();
   p.sl         = OrderStopLoss();
   p.closed     = OrderCloseTime() > 0;
   p.closePx    = OrderClosePrice();
   p.gross      = OrderProfit();
   p.commission = OrderCommission();
   p.swap       = OrderSwap();
   p.pnl        = p.gross + p.swap + p.commission;
   p.openT      = OrderOpenTime();
   p.closeT     = OrderCloseTime();
   p.comment    = OrderComment();
   return true;
}

int PaperOpen(int type, double lots, double price, double sl, int stage)
{
   int cnt = (int)GV("pcnt") + 1;
   SV("pcnt", cnt);
   int t = 900000000 + cnt;
   GlobalVariableSet(PK(t, "type"), type);
   GlobalVariableSet(PK(t, "lots"), lots);
   GlobalVariableSet(PK(t, "open"), price);
   GlobalVariableSet(PK(t, "sl"), sl);
   GlobalVariableSet(PK(t, "closed"), 0);
   GlobalVariableSet(PK(t, "closepx"), 0);
   GlobalVariableSet(PK(t, "comm"), -lots * CostPerLotUSD);
   GlobalVariableSet(PK(t, "gross"), 0);
   GlobalVariableSet(PK(t, "opent"), (double)TimeCurrent());
   GlobalVariableSet(PK(t, "closet"), 0);
   GlobalVariableSet(PK(t, "stage"), stage);
   return t;
}

void PaperClose(int t, double price)
{
   PosInfo p;
   if (!PaperGet(t, p) || p.closed) return;
   double gross = MoneyForMove(Dir(p.type) * (price - p.open), p.lots, TickSize(), TickValue());
   GlobalVariableSet(PK(t, "closed"), 1);
   GlobalVariableSet(PK(t, "closepx"), price);
   GlobalVariableSet(PK(t, "gross"), gross);
   GlobalVariableSet(PK(t, "closet"), (double)TimeCurrent());
   SV("pbal", GV("pbal") + gross + p.commission);
}

void PaperPurge(int t)
{
   string f[] = {"type", "lots", "open", "sl", "closed", "closepx", "comm", "gross", "opent", "closet", "stage"};
   for (int i = 0; i < ArraySize(f); i++) GlobalVariableDel(PK(t, f[i]));
}

// Paper stops: a BUY stops when Bid reaches its stop, a SELL when Ask does. The fill is the price seen.
void PaperTick()
{
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      PosInfo p;
      if (t <= 0 || !PaperGet(t, p) || p.closed || p.sl == 0) continue;
      if (p.type == OP_BUY && Bid <= p.sl) PaperClose(t, Bid);
      if (p.type == OP_SELL && Ask >= p.sl) PaperClose(t, Ask);
   }
}

double PaperFloating()
{
   double sum = 0;
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      PosInfo p;
      if (t <= 0 || !PaperGet(t, p) || p.closed) continue;
      sum += MoneyForMove(Dir(p.type) * (ClosePx(p.type) - p.open), p.lots, TickSize(), TickValue()) + p.commission;
   }
   return sum;
}

double Bal() { return gSim ? GV("pbal") : AccountBalance(); }
double Eq()  { return gSim ? GV("pbal") + PaperFloating() : AccountEquity(); }

int BrokerOpen(int type, double lots, double price, double sl, int stage, int &err)
{
   err = 0;
   if (gSim) return PaperOpen(type, lots, price, sl, stage);
   ResetLastError();
   int t = OrderSend(Symbol(), type, lots, price, SlippagePoints, sl, 0, "P3S" + IntegerToString(stage), MagicNumber, 0,
                     type == OP_BUY ? clrBlue : clrRed);
   if (t < 0) err = GetLastError();
   return t;
}

bool BrokerModify(int t, double newSL, int &err)
{
   err = 0;
   PosInfo p;
   if (!GetPos(t, p) || p.closed) { err = -1; return false; }
   if (gSim) { GlobalVariableSet(PK(t, "sl"), newSL); return true; }
   if (!OrderSelect(t, SELECT_BY_TICKET)) { err = -1; return false; }
   ResetLastError();
   if (!OrderModify(t, OrderOpenPrice(), newSL, OrderTakeProfit(), 0, clrGreen)) { err = GetLastError(); return false; }
   return true;
}

bool BrokerClose(int t)
{
   PosInfo p;
   if (!GetPos(t, p) || p.closed) return false;
   RefreshRates();
   if (gSim) { PaperClose(t, ClosePx(p.type)); return true; }
   if (!OrderSelect(t, SELECT_BY_TICKET)) return false;
   if (!OrderClose(t, OrderLots(), ClosePx(p.type), SlippagePoints, clrWhite))
   {
      Print("P3: close failed on ticket ", t, ". Error ", GetLastError());
      return false;
   }
   return true;
}

bool MarginOk(int type, double lots)
{
   if (!gSim)
   {
      ResetLastError();
      double fm = AccountFreeMarginCheck(Symbol(), type, lots);
      return !(fm <= 0 || GetLastError() == ERR_NOT_ENOUGH_MONEY);
   }
   double perLot = MarketInfo(Symbol(), MODE_MARGINREQUIRED);
   double used = 0;
   for (int st = 1; st <= 3; st++)
   {
      PosInfo p;
      if (GetPos((int)GV(SK("t", st)), p) && !p.closed) used += p.lots * perLot;
   }
   return perLot > 0 && AccountFreeMargin() - used - lots * perLot > 0;
}

int CountBrokerOpen()
{
   int c = 0;
   if (gSim)
   {
      for (int st = 1; st <= 3; st++)
      {
         PosInfo p;
         if (GetPos((int)GV(SK("t", st)), p) && !p.closed) c++;
      }
      return c;
   }
   for (int i = OrdersTotal() - 1; i >= 0; i--)
      if (OrderSelect(i, SELECT_BY_POS, MODE_TRADES) && Ours()) c++;
   return c;
}

int StageOfTicket(int t)
{
   for (int st = 1; st <= 3; st++) if ((int)GV(SK("t", st)) == t) return st;
   return 0;
}

//+------------------------------------------------------------------+
//| Structure (spec 5)                                               |
//+------------------------------------------------------------------+
bool BuildStructure(ENUM_TIMEFRAMES tf, double minMove, double stepMin, string tag, int &dir,
                    double &h1, double &h2, double &l1, double &l2)
{
   dir = 0; h1 = 0; h2 = 0; l1 = 0; l2 = 0;
   if (iBars(Symbol(), tf) < LookbackBars + 6) return false;
   double cl[];
   ArrayResize(cl, LookbackBars + 3);
   cl[0] = 0;
   for (int s = 1; s <= LookbackBars + 2; s++) cl[s] = iClose(Symbol(), tf, s);
   return GroupSwings(cl, LookbackBars, minMove, stepMin, tf, LogSwings, tag, dir, h1, h2, l1, l2);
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
      Print("P3: structure ", DirText(g15Dir), " on the primary timeframe, ", DirText(g1HDir), " on the confirmation timeframe, ATR ", DoubleToString(gAtr, 2));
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
void RefreshOps()
{
   if (gSim) { gOps = 0; return; }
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

void CloseAllBot(string why, int code)
{
   SV("cx", code);
   Print("P3: closing all bot positions: ", why);
   LogEvent("CLOSE_ALL", 0, 0, Bid, 0, why);
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      if (t > 0) BrokerClose(t);
   }
   if (gSim) return;
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int ty = OrderType();
      if (ty == OP_BUY || ty == OP_SELL) BrokerClose(OrderTicket());
      else if (!OrderDelete(OrderTicket())) Print("P3: could not cancel pending order ", OrderTicket(), ". Error ", GetLastError());
   }
}

void UpdateSession()
{
   datetime day = iTime(Symbol(), PERIOD_D1, 0);
   if ((datetime)GV("sday") != day)
   {
      bool had = GV("sday") > 0;
      SV("sday", (double)day);
      SV("sbase", (double)TimeCurrent());
      SV("sbal", Bal());
      SV("seq", Eq());
      SV("halt", 0);
      SV("mile", 0);
      gOps = 0;
      gLastOpsScan = 0;
      gObserveUntil = TimeCurrent() + ObservationMinutes * 60;
      Print("P3: new session ", TimeToString(day, TIME_DATE), ". Start balance ", DoubleToString(Bal(), 2), ", equity ", DoubleToString(Eq(), 2),
            ". Observing until ", TimeToString(gObserveUntil, TIME_MINUTES), ".");
      LogEvent("SESSION", 0, 0, Bid, 0, "new session, start balance " + DoubleToString(Bal(), 2) + ", equity " + DoubleToString(Eq(), 2));
      if (had && CloseSequenceAtRollover && GV("act") > 0) CloseAllBot("session rollover policy", 3);
   }
   if (GV("halt") > 0) return;

   RefreshOps();
   double perf = Eq() - GV("seq") - gOps;   // equity change this session, deposits and withdrawals removed
   double sb = GV("sbal"), se = GV("seq");

   if (DailyLossCutoffPercent > 0 && se > 0 && perf <= -se * DailyLossCutoffPercent / 100.0)
   {
      CloseAllBot("daily loss cutoff (" + DoubleToString(perf, 2) + ")", 2);
      SV("halt", 1);
      Notify("Session halted: daily loss cutoff reached (" + DoubleToString(perf, 2) + ").");
      return;
   }
   if (ProfitCeilingPercent > 0 && sb > 0 && perf >= sb * ProfitCeilingPercent / 100.0)
   {
      CloseAllBot("profit ceiling (+" + DoubleToString(perf, 2) + ")", 1);
      SV("halt", 1);
      Notify("Session halted: profit ceiling reached (+" + DoubleToString(perf, 2) + ").");
      return;
   }
   if (ProfitMilestonePercent > 0 && GV("mile") <= 0 && sb > 0 && perf >= sb * ProfitMilestonePercent / 100.0)
   {
      SV("mile", 1);
      Print("P3: session milestone reached (+", DoubleToString(perf, 2), "). Continuing only if every rule still allows it.");
      LogEvent("MILESTONE", 0, 0, Bid, 0, "session result " + DoubleToString(perf, 2));
   }
}

//+------------------------------------------------------------------+
//| Position helpers                                                 |
//+------------------------------------------------------------------+
double Fav(int t, int type)
{
   PosInfo p;
   if (!GetPos(t, p)) return 0;
   RefreshRates();
   return Dir(type) * (ClosePx(type) - p.open);
}

bool Prot(int t)
{
   PosInfo p;
   if (!GetPos(t, p) || p.closed || p.sl == 0) return false;
   double need = p.open + Dir(p.type) * ProtectDollars;
   return Dir(p.type) * (p.sl - need) > -Point / 2.0;
}

double StopOf(int t)  { PosInfo p; return GetPos(t, p) ? p.sl : 0; }
double EntryOf(int t) { PosInfo p; return GetPos(t, p) ? p.open : 0; }

// Move a stop. Never loosens. True only if the stop is CONFIRMED at or beyond newSL afterwards.
bool MoveStop(int t, double newSL)
{
   PosInfo p;
   if (!GetPos(t, p) || p.closed) return false;
   int ty = p.type;
   newSL = NormalizeDouble(newSL, Digits);
   if (p.sl != 0 && !MoreProt(ty, newSL, p.sl)) return Dir(ty) * (p.sl - newSL) > -Point / 2.0;   // already at or beyond

   RefreshRates();
   double mkt = ClosePx(ty);
   if (Dir(ty) * (mkt - newSL) < MinStopDist())
   {
      Reject("Stop on ticket " + IntegerToString(t) + " waits: the new stop would be closer to price than the broker allows. Existing protection kept.");
      return false;
   }
   double fz = MarketInfo(Symbol(), MODE_FREEZELEVEL) * Point;
   if (p.sl != 0 && fz > 0 && MathAbs(mkt - p.sl) <= fz)
   {
      Reject("Stop on ticket " + IntegerToString(t) + " waits: price is inside the broker's freeze level.");
      return false;
   }

   int err = 0;
   bool sent = BrokerModify(t, newSL, err);
   PosInfo q;
   bool verified = sent && GetPos(t, q) && !q.closed && Dir(ty) * (q.sl - newSL) > -Point / 2.0;
   int st = StageOfTicket(t);
   LogEvent("STOP_MOVE", st, t, mkt, newSL, (verified ? "confirmed" : "NOT confirmed") + ", old stop " + DoubleToString(p.sl, Digits) + (sent ? "" : ", error " + IntegerToString(err)));
   if (!sent)
   {
      gModFails++;
      Reject("Stop modification failed on ticket " + IntegerToString(t) + " (error " + IntegerToString(err) + "). Not counted as done.");
      if (gModFails >= MaxModifyFailures) EnterExecutionError("stop modifications keep failing (" + IntegerToString(gModFails) + " in a row, last error " + IntegerToString(err) + ")");
      return false;
   }
   if (!verified)
   {
      EnterExecutionError("the broker accepted a stop modification on ticket " + IntegerToString(t) + " but the actual stop does not match");
      return false;
   }
   gModFails = 0;
   if (st > 0) SV(SK("sl", st), q.sl);
   return true;
}

//+------------------------------------------------------------------+
//| Emergency stop, risk gate and order entry (spec 6, 7, 8, 16)     |
//+------------------------------------------------------------------+
double StructuralStop(int type, double entry, string &why)
{
   double swing = (type == OP_BUY) ? g15L1 : g15H1;
   if (swing <= 0 || gAtr <= 0) { why = "no confirmed structural swing"; return 0; }
   double sl = NormalizeDouble(EmergencyStopPrice(type, swing, gAtr, StopBufferATRMult), Digits);
   double dist = Dir(type) * (entry - sl);
   if (dist <= 0) { why = "the structural stop is on the wrong side of price"; return 0; }
   if (Dir(type) * (ClosePx(type) - sl) < MinStopDist()) { why = "the structural stop is closer than the broker allows"; return 0; }
   if (dist > MaxStopATRMult * gAtr)
   {
      why = "the structural stop is " + DoubleToString(dist, 2) + " away, over the limit of " + DoubleToString(MaxStopATRMult * gAtr, 2) + " (" + DoubleToString(MaxStopATRMult, 1) + " x ATR)";
      return 0;
   }
   return sl;
}

// Money lost if a stop executes (0 when the stop is already in profit). Uses the broker's tick size and tick value.
double LossAtStop(int type, double lots, double entry, double sl)
{
   if (sl == 0) return 1e9;                   // unprotected: unknown loss, blocks entry
   double pd = Dir(type) * (entry - sl);
   if (pd <= 0) return 0;
   if (TickSize() <= 0 || TickValue() <= 0) return 1e9;
   return MoneyForMove(pd, lots, TickSize(), TickValue());
}

// Conservative combined planned risk for the sequence (spec 7). Open profit counts as zero.
double PlannedRisk(int type, double lots, double entry, double sl, string &detail)
{
   double realized = MathMax(0.0, -GV("real"));
   double openLoss = 0, slip = 0;
   for (int st = 1; st <= 3; st++)
   {
      PosInfo p;
      if (!GetPos((int)GV(SK("t", st)), p) || p.closed) continue;
      openLoss += LossAtStop(p.type, p.lots, p.open, p.sl);
      slip     += MoneyForMove(SlippageAllowance, p.lots, TickSize(), TickValue());   // slippage allowance on each open stop
   }
   double prop = LossAtStop(type, lots, entry, sl);
   double cost = lots * CostPerLotUSD + MoneyForMove(SlippageAllowance, lots, TickSize(), TickValue()) + slip;
   detail = "realized losses " + DoubleToString(realized, 2) + " + open positions at their stops " + DoubleToString(openLoss, 2) +
            " + this position " + DoubleToString(prop, 2) + " + costs " + DoubleToString(cost, 2);
   return realized + openLoss + prop + cost;
}

bool UncertainError(int err)
{
   return err == 128 || err == 4 || err == 6 || err == 8 || err == 137 || err == 146;   // timeout, busy, no connection
}

void RecordEntry(int stage, int ticket, double intended, double intendedSL, double planned, double swing)
{
   PosInfo p;
   if (!GetPos(ticket, p)) return;
   SV(SK("ent", stage), p.open);
   SV(SK("isl", stage), intendedSL);   // the INTENDED emergency stop, so the error procedure can re-attach it
   SV(SK("sl", stage), p.sl);
   SV(SK("spr", stage), Ask - Bid);
   SV(SK("slp", stage), Dir(p.type) * (p.open - intended));
   SV(SK("mrg", stage), MarketInfo(Symbol(), MODE_MARGINREQUIRED) * p.lots);
   SV(SK("rsk", stage), planned);
   SV(SK("swg", stage), swing);
   SV(SK("atr", stage), gAtr);
}

bool OpenStage(int stage, int type)
{
   string nm = "Position " + IntegerToString(stage);
   double lots = (stage == 1) ? Lots1 : (stage == 2) ? Lots2 : Lots3;
   string why = "";

   if (GV("err") > 0)  { Reject(nm + " rejected: EXECUTION_ERROR is active."); return false; }
   if (GV("req") > 0)  { Reject(nm + " rejected: an earlier order request is unresolved."); return false; }
   if (!SpecOk(why))   { Reject(nm + " rejected: " + why + "."); return false; }
   if (!DataFresh(why)) { Reject(nm + " rejected: " + why + "."); return false; }
   if (!LotOk(lots, why)) { Reject(nm + " rejected: " + why + ". Size not changed."); return false; }
   RefreshRates();
   if (Ask - Bid > MaxSpreadDollars)
   {
      Reject(nm + " rejected: spread " + DoubleToString(Ask - Bid, 2) + " is above " + DoubleToString(MaxSpreadDollars, 2) + ".");
      return false;
   }
   double entry = (type == OP_BUY) ? Ask : Bid;
   double sl = StructuralStop(type, entry, why);
   if (sl == 0) { Reject(nm + " rejected: " + why + "."); return false; }

   double allow = (stage == 1) ? RiskAllowanceMoney(Bal(), SequenceRiskPercent) : GV("allow");
   string det = "";
   double planned = PlannedRisk(type, lots, entry, sl, det);
   gPlanned = planned;
   gAllow   = allow;
   if (!RiskGatePasses(planned, allow))
   {
      Reject(nm + " rejected by the " + DoubleToString(SequenceRiskPercent, 1) + "% risk gate: planned " + DoubleToString(planned, 2) +
             " > allowed " + DoubleToString(allow, 2) + " (" + det + "). Lot size not changed.");
      return false;
   }
   if (!MarginOk(type, lots))
   {
      Reject(nm + " rejected: not enough free margin for " + DoubleToString(lots, 2) + " lots.");
      return false;
   }

   // Unresolved-request record (spec 19): written BEFORE the order is sent.
   SV("req", stage);
   SV("reqt", (double)TimeCurrent());
   SV("rbal", Bal());
   SV("rallow", allow);
   SV("rtype", type);

   int err = 0;
   int ticket = BrokerOpen(type, lots, entry, sl, stage, err);
   if (ticket < 0)
   {
      if (UncertainError(err))
      {
         Reject(nm + ": no confirmation from the broker (error " + IntegerToString(err) + "). The request stays unresolved; no new entries until it is reconciled.");
         return false;
      }
      SV("req", 0);
      Reject(nm + " rejected by the broker, which requires the stop with the order (error " + IntegerToString(err) + "). No order without a stop is ever sent.");
      return false;
   }

   // Record the ticket at once so a restart can never open a duplicate.
   if (stage == 1)
   {
      SV("act", 1);
      SV("dir", type);
      SV("sid", (double)TimeCurrent());
      SV("mode", gSim ? 0 : 1);
      SV("tmode", 0);                 // trading mode: 0 = normal (Newsday is disabled in this version)
      SV("symh", SymHash());
      SV("startbal", Bal());
      SV("allow", allow);
      SV("real", 0);
      SV("tbase", 0); SV("tref", 0); SV("tsteps", 0); SV("cx", 0);
      for (int k = 1; k <= 3; k++) { SV(SK("t", k), 0); SV(SK("o", k), 0); }
   }
   SV(SK("t", stage), ticket);
   SV(SK("o", stage), 1);
   SV("req", 0);

   // Confirm the actual order: lot size, fill and the attached stop.
   PosInfo p;
   if (!GetPos(ticket, p) || p.closed)
   {
      EnterExecutionError(nm + " was sent but cannot be read back from the broker");
      return false;
   }
   RecordEntry(stage, ticket, entry, sl, planned, (type == OP_BUY) ? g15L1 : g15H1);
   LogEvent("ENTRY", stage, ticket, p.open, p.sl, (type == OP_BUY ? "BUY " : "SELL ") + DoubleToString(p.lots, 2) + " lots, planned risk " + DoubleToString(planned, 2) +
            " of " + DoubleToString(allow, 2) + ", trend M15 " + DirText(g15Dir) + " / H1 " + DirText(g1HDir));
   Print("P3: opened ", nm, " ", (type == OP_BUY ? "BUY " : "SELL "), DoubleToString(p.lots, 2), " at ", DoubleToString(p.open, Digits),
         " (intended ", DoubleToString(entry, Digits), "), emergency stop ", DoubleToString(p.sl, Digits), ", planned risk ", DoubleToString(planned, 2),
         " of ", DoubleToString(allow, 2), (gSim ? " [PAPER]" : ""));
   if (MathAbs(p.lots - lots) > 1e-6)
   {
      EnterExecutionError(nm + " filled with " + DoubleToString(p.lots, 2) + " lots instead of " + DoubleToString(lots, 2));
      return true;
   }
   if (p.sl == 0 || MathAbs(p.sl - sl) > 2 * Point)
   {
      // Spec 16: an unexpected unprotected position triggers the error procedure; no further entries.
      EnterExecutionError(nm + " is open without the required emergency stop");
      ErrorProcedure();
      return true;
   }
   gStatus = "Opened " + nm + ".";
   return true;
}

//+------------------------------------------------------------------+
//| Managing the sequence (spec 8, 9, 14)                            |
//+------------------------------------------------------------------+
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

// +TrailStepDollars for every completed TrailTriggerDollars since the saved reference. Cumulative, never loosened.
void Trail(int type, int t1, int t2, int t3)
{
   double ref = GV("tref"), base = GV("tbase");
   int done = (int)GV("tsteps");
   RefreshRates();
   int n = TrailStepsDone(type, ref, ClosePx(type), TrailTriggerDollars);
   if (n <= done) return;

   double target = TrailTargetPrice(type, base, n, TrailStepDollars);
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
      LogEvent("TRAIL", 0, 0, ClosePx(type), target, "step " + IntegerToString(n));
   }
}

void ManageSequence(int st)
{
   int  type = (int)GV("dir");
   int  t1 = (int)GV("t1"), t2 = (int)GV("t2"), t3 = (int)GV("t3");

   // A position open without a stop is an execution error, never silently accepted.
   int ts[3];
   ts[0] = t1; ts[1] = t2; ts[2] = t3;
   for (int i = 0; i < 3; i++)
   {
      PosInfo p;
      if (ts[i] > 0 && GetPos(ts[i], p) && !p.closed && p.sl == 0)
      {
         EnterExecutionError("position " + IntegerToString(i + 1) + " (ticket " + IntegerToString(ts[i]) + ") is open without a stop");
         ErrorProcedure();
         return;
      }
   }

   // Profit stops at each position's own trigger, then matching the earlier stops.
   if (t1 > 0 && !Prot(t1) && Fav(t1, type) >= TriggerDollars) MoveStop(t1, ProfitStopPrice(type, EntryOf(t1), ProtectDollars));
   if (t2 > 0 && !Prot(t2) && Fav(t2, type) >= TriggerDollars) MoveStop(t2, ProfitStopPrice(type, EntryOf(t2), ProtectDollars));
   if (t3 > 0 && !Prot(t3) && Fav(t3, type) >= TriggerDollars) MoveStop(t3, ProfitStopPrice(type, EntryOf(t3), ProtectDollars));
   AlignStops(type, t1, t2, t3);

   // Trailing only after stage-three protection is complete.
   if (GV("tref") <= 0 && StageThreeComplete(type, t1, t2, t3))
   {
      SV("tref", ClosePx(type));
      SV("tbase", StopOf(t3));
      SV("tsteps", 0);
      Print("P3: stage-three protection complete. Trailing reference ", DoubleToString(ClosePx(type), Digits), ", shared stop ", DoubleToString(StopOf(t3), Digits), ".");
      LogEvent("TRAIL_START", 0, 0, ClosePx(type), StopOf(t3), "stage three confirmed");
   }
   if (GV("tref") > 0) Trail(type, t1, t2, t3);

   // Optional and NOT in the spec: close an unprotected later position once Position 1 is gone.
   if (CloseLeftoverWhenP1Gone && t1 == 0 && GV("o1") > 0)
   {
      if (t2 > 0 && !Prot(t2)) { SV("cx", 5); BrokerClose(t2); }
      if (t3 > 0 && !Prot(t3)) { SV("cx", 5); BrokerClose(t3); }
   }

   // Next stages. Only from a verified protected state, with the session running and no error.
   if (GV("halt") > 0 || GV("err") > 0) return;
   if (TimeCurrent() < gLastStageTry + 10) return;

   if (st == ST_P1_PROTECTED && GV("o2") <= 0)
   {
      if (!TrendEligible(type)) { gStatus = "Position 2 waits: the trend is no longer confirmed."; return; }
      gLastStageTry = TimeCurrent();
      if (gTransientLogged != ST_P2_ELIGIBILITY) { gTransientLogged = ST_P2_ELIGIBILITY; LogEvent("STATE", 2, t1, Bid, 0, "6 P2_ELIGIBILITY"); }
      OpenStage(2, type);
      return;
   }
   if (st == ST_P2_PROTECTED && GV("o3") <= 0)
   {
      if (!TrendEligible(type)) { gStatus = "Position 3 waits: the trend is no longer confirmed."; return; }
      gLastStageTry = TimeCurrent();
      if (gTransientLogged != ST_P3_ELIGIBILITY) { gTransientLogged = ST_P3_ELIGIBILITY; LogEvent("STATE", 3, t2, Bid, 0, "9 P3_ELIGIBILITY"); }
      OpenStage(3, type);
   }
}

//+------------------------------------------------------------------+
//| Ticket bookkeeping and logs (spec 19, 22)                        |
//+------------------------------------------------------------------+
string CloseCodeText(int c)
{
   if (c == 1) return "bot close: session profit ceiling";
   if (c == 2) return "bot close: daily loss cutoff";
   if (c == 3) return "bot close: session rollover policy";
   if (c == 4) return "bot close: error procedure";
   if (c == 5) return "bot close: leftover option";
   return "other (manual or broker action)";
}

string ExitReason(PosInfo &p)
{
   if (p.sl != 0 && MathAbs(p.closePx - p.sl) <= 0.50)
      return (Dir(p.type) * (p.sl - p.open) > 0) ? "profit stop" : "emergency stop";
   int cx = (int)GV("cx");
   if (cx > 0) return CloseCodeText(cx);
   return "other (manual or broker action)";
}

void LogTrade(PosInfo &p, int stage)
{
   if (!WriteCsvLogs) return;
   string fn = "P3_" + IntegerToString(AccountNumber()) + "_trades.csv";
   int h = FileOpen(fn, FILE_READ | FILE_WRITE | FILE_CSV | FILE_SHARE_READ | FILE_SHARE_WRITE, ',');
   if (h == INVALID_HANDLE) return;
   if (FileSize(h) == 0)
      FileWrite(h, "close_time", "mode", "sid", "stage", "dir", "ticket", "open_time", "entry", "lots", "initial_sl", "last_sl", "exit_price", "exit_reason",
                "gross", "commission", "swap", "net", "spread_entry", "slippage", "margin", "risk_at_entry", "swing", "atr", "session", "entry_reason");
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, TimeToString(p.closeT, TIME_DATE | TIME_SECONDS), ModeText(), (long)GV("sid"), stage, (p.type == OP_BUY ? "BUY" : "SELL"), p.ticket,
             TimeToString(p.openT, TIME_DATE | TIME_SECONDS), DoubleToString(p.open, Digits), DoubleToString(p.lots, 2),
             DoubleToString(GV(SK("isl", stage)), Digits), DoubleToString(p.sl, Digits), DoubleToString(p.closePx, Digits), ExitReason(p),
             DoubleToString(p.gross, 2), DoubleToString(p.commission, 2), DoubleToString(p.swap, 2), DoubleToString(p.pnl, 2),
             DoubleToString(GV(SK("spr", stage)), 2), DoubleToString(GV(SK("slp", stage)), 2), DoubleToString(GV(SK("mrg", stage)), 2),
             DoubleToString(GV(SK("rsk", stage)), 2), DoubleToString(GV(SK("swg", stage)), Digits), DoubleToString(GV(SK("atr", stage)), 2),
             TimeToString((datetime)GV("sday"), TIME_DATE), "structure M15+H1 agree, stage gates passed");
   FileClose(h);
}

void SyncTickets()
{
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      if (t <= 0) continue;
      PosInfo p;
      bool found = GetPos(t, p);
      if (found && !p.closed) continue;                       // still open
      if (!found)
      {
         EnterExecutionError("ticket " + IntegerToString(t) + " is not in the open orders or the account history. Set Account History to All History and check the account");
         continue;
      }
      Print("P3: Position ", st, " closed at ", DoubleToString(p.closePx, Digits), ", net P/L ", DoubleToString(p.pnl, 2), ", ", ExitReason(p), ".");
      LogEvent("EXIT", st, t, p.closePx, p.sl, ExitReason(p) + ", net " + DoubleToString(p.pnl, 2));
      LogTrade(p, st);
      SV("real", GV("real") + p.pnl);
      SV(SK("t", st), 0);
      SV(SK("h", st), t);
   }
}

void FinishIfDone()
{
   if (GV("act") <= 0) return;
   if (GV("t1") > 0 || GV("t2") > 0 || GV("t3") > 0) return;
   Print("P3: sequence FINISHED. Realized net ", DoubleToString(GV("real"), 2), ". A new sequence needs a new trend confirmation.");
   LogEvent("SEQ_END", 0, 0, Bid, 0, "realized net " + DoubleToString(GV("real"), 2));
   for (int k = 1; k <= 3; k++)
   {
      if (gSim && GV(SK("h", k)) > 0) PaperPurge((int)GV(SK("h", k)));
      SV(SK("t", k), 0); SV(SK("o", k), 0); SV(SK("h", k), 0);
      SV(SK("ent", k), 0); SV(SK("isl", k), 0); SV(SK("sl", k), 0);
   }
   SV("act", 0); SV("dir", 0); SV("startbal", 0); SV("allow", 0); SV("real", 0);
   SV("tbase", 0); SV("tref", 0); SV("tsteps", 0); SV("cx", 0);
   gLastFinishBar = iTime(Symbol(), StructTF, 0);
   gTransientLogged = -1;
}

//+------------------------------------------------------------------+
//| Reconciliation, unresolved requests, error procedure (spec 16-19)|
//+------------------------------------------------------------------+
void AdoptOrder(int tk, int st)
{
   if (!OrderSelect(tk, SELECT_BY_TICKET)) return;
   int ty = OrderType();
   if (st == 1 && GV("act") <= 0)
   {
      SV("act", 1);
      SV("dir", ty);
      SV("sid", (double)TimeCurrent());
      SV("mode", 1);
      SV("tmode", 0);
      SV("symh", SymHash());
      SV("startbal", GV("rbal"));
      SV("allow", GV("rallow"));
      SV("real", 0);
      SV("tbase", 0); SV("tref", 0); SV("tsteps", 0); SV("cx", 0);
      for (int k = 1; k <= 3; k++) { SV(SK("t", k), 0); SV(SK("o", k), 0); }
   }
   SV(SK("t", st), tk);
   SV(SK("o", st), 1);
   RecordEntry(st, tk, OrderOpenPrice(), OrderStopLoss(), GV("rallow"), 0);
   Print("P3: ADOPTED broker order ", tk, " as Position ", st, " after an unresolved request.");
   LogEvent("ADOPT", st, tk, OrderOpenPrice(), OrderStopLoss(), "order found at the broker after an unconfirmed request");
}

void ResolveRequest()
{
   int st = (int)GV("req");
   if (st <= 0) return;
   if (gSim) { SV("req", 0); return; }
   datetime reqt = (datetime)GV("reqt");
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      if (StringFind(OrderComment(), "P3S" + IntegerToString(st)) != 0) continue;
      if (OrderOpenTime() < reqt - 10) continue;
      int tk = OrderTicket();
      if ((int)GV(SK("t", st)) == tk) { SV("req", 0); return; }
      if ((int)GV(SK("t", st)) > 0) continue;
      AdoptOrder(tk, st);
      SV("req", 0);
      return;
   }
   if (TimeCurrent() - reqt > 180)
   {
      Print("P3: order request for Position ", st, " lapsed: no matching order at the broker. Entries may resume.");
      LogEvent("REQ_LAPSED", st, 0, Bid, 0, "no matching broker order after 180 seconds");
      SV("req", 0);
   }
}

// Broker state against saved state. If they disagree: do not guess, suspend new entries.
void ReconcileBroker(string where)
{
   if (gSim) return;
   gLastRecon = TimeCurrent();
   int saved = 0;
   for (int st = 1; st <= 3; st++) if ((int)GV(SK("t", st)) > 0) saved++;
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int tk = OrderTicket();
      if (tk == (int)GV("t1") || tk == (int)GV("t2") || tk == (int)GV("t3")) continue;
      if (GV("req") > 0) continue;   // ResolveRequest will try to adopt it
      EnterExecutionError("broker position " + IntegerToString(tk) + " is not in the saved bot state (" + where + ")");
   }
   if (saved > 3) EnterExecutionError("more than three saved tickets");
}

// Validated emergency procedure (proposed; the operator must confirm it before any live use):
// 1. suspend entries (already done)  2. any position without a stop: try once to attach its recorded emergency stop
// 3. if that cannot be confirmed, close it at market  4. notify. Protected positions are left to their stops.
void ErrorProcedure()
{
   if (TimeCurrent() - gLastErrProc < 5) return;
   gLastErrProc = TimeCurrent();
   gStatus = "EXECUTION ERROR: new entries suspended. Set AcknowledgeErrorAndResume = true after checking the account.";

   if (gSim) return;
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int ty = OrderType();
      if ((ty != OP_BUY && ty != OP_SELL) || OrderStopLoss() != 0) continue;
      int tk = OrderTicket();
      int stg = StageOfTicket(tk);
      double isl = (stg > 0) ? GV(SK("isl", stg)) : 0;
      bool fixedIt = false;
      if (isl > 0 && Dir(ty) * (ClosePx(ty) - isl) >= MinStopDist())
      {
         int err = 0;
         if (BrokerModify(tk, isl, err))
         {
            PosInfo q;
            fixedIt = GetPos(tk, q) && q.sl != 0;
         }
      }
      if (!fixedIt)
      {
         SV("cx", 4);
         Print("P3: ERROR PROCEDURE: closing unprotected ticket ", tk);
         LogEvent("ERR_CLOSE", stg, tk, ClosePx(ty), 0, "no stop could be confirmed; closed at market");
         BrokerClose(tk);
      }
      else
         LogEvent("ERR_FIX", stg, tk, ClosePx(ty), isl, "recorded emergency stop attached and confirmed");
   }
}

//+------------------------------------------------------------------+
//| State machine (spec 18)                                          |
//+------------------------------------------------------------------+
int DeriveState()
{
   if (GV("err") > 0) return ST_EXECUTION_ERROR;

   if (GV("act") > 0)
   {
      int t1 = (int)GV("t1"), t2 = (int)GV("t2"), t3 = (int)GV("t3");
      int type = (int)GV("dir");
      if (GV("tref") > 0) return ST_TRAILING_ONLY;
      if (GV("o3") > 0 && t3 > 0) return StageThreeComplete(type, t1, t2, t3) ? ST_P3_PROTECTED : ST_P3_ACTIVE;
      if (GV("o2") > 0 && t2 > 0)
      {
         bool p2Done = (t1 <= 0 || Dir(type) * (StopOf(t1) - StopOf(t2)) > -Point / 2.0) && Prot(t2);
         return p2Done ? ST_P2_PROTECTED : ST_P2_ACTIVE;
      }
      return (t1 > 0 && Prot(t1)) ? ST_P1_PROTECTED : ST_P1_ACTIVE;
   }
   if (GV("halt") > 0) return ST_SESSION_HALTED;
   datetime bar = iTime(Symbol(), StructTF, 0);
   if (gLastFinishBar > 0 && gLastFinishBar == bar) return ST_SEQUENCE_FINISHED;
   if (TimeCurrent() < gObserveUntil) return ST_OBSERVE;
   if (!(g15Ok && g1HOk) || g15Dir == 0 || g1HDir != g15Dir) return ST_WAIT_FOR_TREND;
   if (gRejectBar == bar) return ST_WAIT_FOR_TREND;
   return ST_P1_ELIGIBILITY;
}

void NoteState(int s)
{
   if (s == gState) return;
   Print("P3: state ", StateName(gState), " -> ", StateName(s));
   LogEvent("STATE", 0, 0, Bid, 0, StateName(gState) + " -> " + StateName(s));
   gState = s;
   SV("state", s);
}

void TryStartSequence()
{
   datetime bar = iTime(Symbol(), StructTF, 0);
   if (bar == gLastAttemptBar) return;      // one attempt per completed primary bar
   gLastAttemptBar = bar;
   int type = (g15Dir > 0) ? OP_BUY : OP_SELL;
   if (CountBrokerOpen() > 0) { Reject("Position 1 rejected: bot positions are already open but no sequence is saved. Reconcile first."); gRejectBar = bar; return; }
   if (!OpenStage(1, type)) gRejectBar = bar;
}

void Run()
{
   if (!gSim && !IsTradeAllowed())
   {
      gStatus = "Trading is OFF. Turn on AutoTrading and tick 'Allow live trading'.";
      return;
   }
   RefreshStructure();
   if (gSim) PaperTick();
   UpdateSession();
   SyncTickets();
   FinishIfDone();
   ResolveRequest();
   if (!gSim && TimeCurrent() - gLastRecon >= 5) ReconcileBroker("periodic check");

   int st = DeriveState();
   NoteState(st);

   if (st == ST_EXECUTION_ERROR)
   {
      ErrorProcedure();
      return;
   }
   if (GV("act") > 0)
   {
      ManageSequence(st);
      FinishIfDone();
      return;
   }
   switch (st)
   {
      case ST_SESSION_HALTED:
         gStatus = "Session halted (profit ceiling or loss cutoff). Trading resumes next broker day.";
         break;
      case ST_SEQUENCE_FINISHED:
         gStatus = "Sequence finished. A new one needs a new bar and a fresh confirmation.";
         break;
      case ST_OBSERVE:
         gStatus = "Observing the market until " + TimeToString(gObserveUntil, TIME_MINUTES) + " before Position 1.";
         break;
      case ST_WAIT_FOR_TREND:
         if (gRejectBar != iTime(Symbol(), StructTF, 0))
            gStatus = "WAIT: primary " + DirText(g15Dir) + ", confirmation " + DirText(g1HDir) + ". Both must agree.";
         break;
      case ST_P1_ELIGIBILITY:
         TryStartSequence();
         break;
   }
}

//+------------------------------------------------------------------+
//| Life cycle and panel                                             |
//+------------------------------------------------------------------+
int OnInit()
{
   gSim = SimulationMode;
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
       ProfitMilestonePercent >= ProfitCeilingPercent || DailyLossCutoffPercent < 0 || ObservationMinutes < 0 || TrendStepATRMult < 0 ||
       StaleQuoteSeconds < 10 || MaxModifyFailures < 1)
   {
      Print("P3: invalid inputs. Check lookback (60-400), stage distances (Trigger > Protect > 0) and session percentages.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if (RunSelfTests && !SelfTestsPass())
   {
      Alert("XAUUSD_P_Structure: the rule self-tests FAILED. The bot will not start. See the Experts log.");
      return INIT_FAILED;
   }

   gP = "P3S_" + IntegerToString(AccountNumber()) + "_" + IntegerToString(MagicNumber) + "_";
   if (IsTesting()) GlobalVariablesDeleteAll(gP);
   if (gSim && !GlobalVariableCheck(K("pbal"))) SV("pbal", AccountBalance());

   if (AcknowledgeErrorAndResume && GV("err") > 0)
   {
      SV("err", 0);
      Print("P3: the saved EXECUTION_ERROR was acknowledged by the operator. Reconciliation runs again below.");
      LogEvent("ERR_ACK", 0, 0, Bid, 0, "operator acknowledged the saved execution error");
   }
   if (GV("act") > 0 && (int)GV("mode") != (gSim ? 0 : 1))
      EnterExecutionError("the saved sequence was created in the other mode (simulation versus orders). Close it before switching mode");
   if (GV("act") > 0 && MathAbs(GV("symh") - SymHash()) > 0.5)
      EnterExecutionError("the saved sequence belongs to a different symbol than this chart");
   if (GV("act") > 0 && GV("tmode") != 0)
      EnterExecutionError("the saved sequence was created in a trading mode this build does not run (Newsday)");

   gObserveUntil  = TimeCurrent() + ObservationMinutes * 60;
   gLastTickLocal = TimeLocal();
   gFreshTicks    = 100;
   LogBrokerSpecs();
   ReconcileBroker("start-up");
   ResolveRequest();

   Print("P3: started in ", (gSim ? "SIMULATION (trade-disabled, paper positions only)" : (IsTesting() ? "STRATEGY TESTER mode" : "DEMO order mode")),
         ". Structure ", StructTF, " / ", ConfirmTF, ", displacement ", DoubleToString(DisplacementATRMult, 2), " x ATR, stop buffer ",
         DoubleToString(StopBufferATRMult, 2), " x ATR, max stop ", DoubleToString(MaxStopATRMult, 2), " x ATR, risk ",
         DoubleToString(SequenceRiskPercent, 2), "%, trigger ", DoubleToString(TriggerDollars, 2), ", protect ", DoubleToString(ProtectDollars, 2),
         ", trail ", DoubleToString(TrailStepDollars, 2), " per ", DoubleToString(TrailTriggerDollars, 2), ", magic ", MagicNumber);
   LogEvent("START", 0, 0, Bid, 0, (gSim ? "simulation" : "orders") + ", build 2.00");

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
   datetime nowLocal = TimeLocal();
   if (!IsTesting())
   {
      if (gLastTickLocal > 0 && nowLocal - gLastTickLocal > StaleQuoteSeconds)
      {
         gFreshTicks = 0;
         Print("P3: price ticks resumed after a gap of ", (int)(nowLocal - gLastTickLocal), " seconds. Waiting for fresh ticks before trading.");
      }
      gFreshTicks++;
   }
   gLastTickLocal = nowLocal;
   Run();
   ShowStatus();
}

void ShowStatus()
{
   if (IsTesting() && !IsVisualMode()) return;

   string seq = "none";
   if (GV("act") > 0)
      seq = ((int)GV("dir") == OP_BUY ? "BUY" : "SELL") + " | P1 " + (GV("t1") > 0 ? "open" : (GV("o1") > 0 ? "closed" : "-")) +
            " | P2 " + (GV("t2") > 0 ? "open" : (GV("o2") > 0 ? "closed" : "-")) +
            " | P3 " + (GV("t3") > 0 ? "open" : (GV("o3") > 0 ? "closed" : "-")) +
            (GV("tref") > 0 ? " | trailing step " + IntegerToString((int)GV("tsteps")) : "");

   double perf = Eq() - GV("seq") - gOps;
   Comment("XAUUSD P structure EA v2.00  |  ", (gSim ? "SIMULATION (trade-disabled)" : (IsTesting() ? "TESTER" : "DEMO ORDERS")), "\n",
           "State: ", StateName(gState), (GV("err") > 0 ? "   ** ERROR: ENTRIES SUSPENDED **" : ""), "\n",
           "AutoTrading: ", (IsTradeAllowed() ? "ON" : "OFF"), "   Server time ", TimeToString(TimeCurrent(), TIME_MINUTES), "\n",
           "Trend: primary ", DirText(g15Dir), ", confirmation ", DirText(g1HDir), "   ATR ", DoubleToString(gAtr, 2), "\n",
           "Spread: ", DoubleToString(Ask - Bid, 2), "  (max ", DoubleToString(MaxSpreadDollars, 2), ")\n",
           "Session: ", DoubleToString(perf, 2), "  (milestone +", DoubleToString(ProfitMilestonePercent, 0), "%, ceiling +", DoubleToString(ProfitCeilingPercent, 0),
           "%, cutoff -", DoubleToString(DailyLossCutoffPercent, 0), "%)", (GV("halt") > 0 ? "  HALTED" : ""), "\n",
           "Sequence: ", seq, "\n",
           "Last risk check: planned ", DoubleToString(gPlanned, 2), " of allowed ", DoubleToString(gAllow, 2), "\n",
           "Status: ", gStatus);
}
//+------------------------------------------------------------------+
