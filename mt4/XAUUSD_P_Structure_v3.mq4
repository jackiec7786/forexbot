//+------------------------------------------------------------------+
//|                                         XAUUSD_P_Structure_v3.mq4 |
//|  XAU/USD three-position system. FINAL MASTER SPEC v2.2.          |
//|  DEMO ONLY. Starts TRADE-DISABLED (SimulationMode = true).       |
//|                                                                  |
//|  NOT COMPILED OR RUN by its author: no MetaEditor was available. |
//|  Read docs/P_STRUCTURE_V3.md (conformance matrix + blockers)     |
//|  before use. Compile it yourself and send the compile log.       |
//|                                                                  |
//|  Layers: pure integer-tick rules (mirrored by                    |
//|  tests/p3_reference_model_v3.py) -> durable state store ->       |
//|  broker layer (real orders OR isolated paper ledger) ->          |
//|  gates and entries -> protection / trailing / exit -> audit.     |
//|                                                                  |
//|  All distances in XAU/USD (1.60, 0.25, 0.30, 0.60, 0.40 x ATR)   |
//|  are PRICE movements. Every price comparison is done on INTEGER  |
//|  TICKS, never on floating point prices (v2.00 defect fixed).     |
//+------------------------------------------------------------------+
#property strict
#property version   "3.00"
#property description "XAU/USD three-position system, final master spec v2.2. DEMO ONLY. Starts trade-disabled."

#define BUILD_TAG "3.00"

enum BotState
{
   ST_INITIALIZE = 0, ST_OBSERVE = 1, ST_WAIT_FOR_TREND = 2, ST_P1_ELIGIBILITY = 3, ST_P1_ACTIVE = 4,
   ST_P1_PROTECTED = 5, ST_P2_ELIGIBILITY = 6, ST_P2_ACTIVE = 7, ST_P2_PROTECTED = 8, ST_P3_ELIGIBILITY = 9,
   ST_P3_ACTIVE = 10, ST_P3_PROTECTED = 11, ST_TRAILING_ONLY = 12, ST_SEQUENCE_FINISHED = 13,
   ST_SESSION_HALTED = 14, ST_EXECUTION_ERROR = 15
};

input string _m0 = "===== Mode (spec A: trade-disabled by default) =====";
input bool   SimulationMode            = true;   // TRUE = no order is ever sent. Paper positions in an isolated namespace
input bool   PushNotifications         = true;   // Also send operator notices to the phone (MetaQuotes ID needed)
input bool   RunSelfTests              = true;   // Rule self-tests at start (Journal: SELFTEST PASS / FAIL)
input bool   WriteCsvLogs              = true;   // Events, decisions and trades CSV in MQL4\Files
input string AllowedSymbol             = "";     // Explicit broker symbol. Empty = chart symbol must contain XAU or GOLD

input string _o0 = "===== Operator actions (set back to false/0 afterwards) =====";
input bool   AcknowledgeErrorAndResume = false;  // Clears a saved error ONLY if no intent, exit, halt or unknown order remains
input long   OperatorClearIntentNonce  = 0;      // Intent nonce shown in the Journal. With the next input = operator reconciliation
input bool   OperatorAttestsNoExecution = false; // I checked the broker: the request in the nonce above never executed
input bool   OperatorReleaseLock       = false;  // Take over a lock whose owner chart no longer exists (one EA instance only!)
input bool   ManualHalt                = false;  // Blocks new entries. Protective management continues

input string          _s1 = "===== Structure: closing-price swings (spec A, Q2) =====";
input ENUM_TIMEFRAMES StructTF            = PERIOD_M15;
input ENUM_TIMEFRAMES ConfirmTF           = PERIOD_H1;
input int             ATRPeriod           = 14;
input double          DisplacementATRMult = 1.0;     // x M15 ATR(14) at confirmation time (research: 1.5)
input int             LookbackBars        = 300;     // completed bars replayed per timeframe (60-400)
input double          TrendStepATRMult    = 0.0;     // RESEARCH ONLY, baseline 0

input string _s2 = "===== Emergency stop (Q1 Option B, Q3) =====";
input double StopBufferATRMult = 0.4;
input double MaxStopATRMult    = 2.0;

input string _s3 = "===== Fixed lots (spec A) =====";
input double Lots1 = 0.04;
input double Lots2 = 0.08;
input double Lots3 = 0.10;

input string _s4 = "===== Risk (spec C). PROVISIONAL reserves: validate before demo orders =====";
input double SequenceRiskPercent     = 1.0;
input double ExitSlippageReserve     = 0.30;   // g: adverse price slippage at a stop exit. PROVISIONAL
input double EntrySlippageReserve    = 0.20;   // h: adverse price slippage at entry, proposed order only. PROVISIONAL
input double CommissionPerLotRT      = 0.0;    // account currency, round trip per lot. Take from the broker fee schedule
input double FinancingReservePerLot  = 0.0;    // account currency per lot reserved for swap/financing
input bool   ReservesConfirmed       = false;  // must be TRUE before ANY broker demo order (simulation and tester are exempt)

input string _s5 = "===== Stages (spec A) - PRICE movements =====";
input double TriggerDollars      = 1.60;
input double ProtectDollars      = 0.25;
input double TrailTriggerDollars = 0.60;
input double TrailStepDollars    = 0.30;

input string _s6 = "===== Session (Q7, Q13) =====";
input int    ObservationMinutes      = 30;
input double ProfitMilestonePercent  = 10.0;
input double ProfitCeilingPercent    = 20.0;
input double DailyLossCutoffPercent  = 5.0;

input string _s7 = "===== Newsday: disabled =====";
input bool   NewsdayEnabled = false;

input string _s8 = "===== Execution safety (Q9, Q10, Q4) =====";
input double MaxSpreadDollars       = 0.60;
input int    QuoteMaxAgeSeconds     = 5;
input int    StageRetrySeconds      = 10;
input int    TempBlockAbandonMinutes = 15;
input int    ProtectionAlertMinutes = 15;
input int    MagicNumber            = 777001;
input int    SlippagePoints         = 30;
input double SimStopSlippage        = 0.10;    // paper stop fills are worse than the stop by this much. PROVISIONAL
input bool   LogSwings              = true;

input string _sn = "===== New York block: USER OVERLAY, not in master spec v2.2 =====";
input bool   BlockNewYork      = true;   // No NEW Position 1 inside the window below. Open sequences are still managed
input int    NYBlockStartHour  = 19;     // broker SERVER hour (0-23), inclusive. Same window as TrendScaler's New York block
input int    NYBlockEndHour    = 2;      // broker SERVER hour (0-23), exclusive. Start > End wraps over midnight

input string _s9 = "===== Margin (spec C). Unknown = no demo entry =====";
input double MarginSafetyBufferPercent = 25.0;  // of used margin, added to the stop-out threshold. PROVISIONAL
input double StressGapPrice            = 1.00;  // extra adverse gap assumed on every open lot. PROVISIONAL
input bool   MarginModelConfirmed      = false; // must be TRUE before ANY broker demo order

#define NONE        -1
#define KMAX        256
#define SWMAX       200
#define EXIT_NONE   0
#define EXIT_EARLY  1
#define EXIT_CEIL   2
#define EXIT_CUT    3
#define EXIT_RISK   4
#define EXIT_ERR    5
#define EXIT_FILL   6
#define EXIT_MANUAL 7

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

struct SwingSet
{
   int      n;
   int      typ[SWMAX];      // +1 high, -1 low
   long     pT[SWMAX];       // price in ticks
   datetime piv[SWMAX];      // pivot bar open time
   datetime conf[SWMAX];     // confirmation time (close of the second right-hand bar)
   double   atr[SWMAX];      // ATR known at confirmation
   bool     alt[SWMAX];      // true = appended as an alternating swing, false = replaced a same-type swing
   int      dir;
   bool     ok;
   int      decisions;       // number of recorded accept / reject decisions (log only)
};

struct StageSnap                // decision snapshot written to the audit log before any send
{
   int    stage;
   int    type;
   long   entryT;
   long   slT;
   long   swingT;
   double atr;
   double bidQ;
   double askQ;
   double riskPlanned;
   double riskAllow;
   double headroom;
   double projected;
   double margin;
   string reason;
};

// ---------------------------------------------------------------- globals
string   gNS            = "";       // state namespace (mode + account + magic)
bool     gSim           = true;
int      gState         = ST_INITIALIZE;
double   gT             = 0.01;     // validated price tick
double   gV             = 1.0;      // money per tick per lot (broker tick value)
datetime gObserveUntil  = 0;
datetime gBar15         = 0;
datetime gBar1H         = 0;
double   gAtr           = 0;
SwingSet gS15;
SwingSet gS1H;
string   gKN[KMAX];
double   gKV[KMAX];
int      gKC            = 0;
bool     gDirty         = false;
long     gGen           = 0;
bool     gPersistOk     = true;
bool     gPersistCorrupt = false;
uint     gTickMono      = 0;
double   gLastBid       = 0;
double   gLastAsk       = 0;
bool     gSawTick       = false;
datetime gLastSrv       = 0;
datetime gLastEval      = 0;
datetime gLastErrProc   = 0;
datetime gLastRecon     = 0;
datetime gLastPoll      = 0;
datetime gLastNotifyT   = 0;
string   gLastNotifyMsg = "";
datetime gLastReasonTime = 0;
string   gLastReason    = "";
string   gStatus        = "Starting up";
bool     gLockHeld      = false;
double   gMyChartCode   = 0;
double   gPlanned       = 0;
double   gAllow         = 0;
int      gModFails      = 0;
bool     gIntentAlerted = false;
datetime gProtBlockSince = 0;
bool     gProtBlockAlerted = false;
string   gLastSwingLog  = "";

//+------------------------------------------------------------------+
//| Pure integer-tick rule functions (mirrored in the Python model)   |
//+------------------------------------------------------------------+
#define TOL 0.000000001

double Dir(int type)                    { return (type == OP_BUY) ? 1.0 : -1.0; }
long   PT(double price, double T)       { return (long)MathRound(price / T); }
double TPx(long t, double T)            { return NormalizeDouble((double)t * T, 8); }
long   FloorT(double x)                 { return (long)MathFloor(x + TOL); }
long   CeilT(double x)                  { return (long)MathCeil(x - TOL); }

// Executable exit quote is Bid for BUY and Ask for SELL; entry quote is Ask for BUY and Bid for SELL.
long ExitQT(int type)                   { return (type == OP_BUY) ? PT(Bid, gT) : PT(Ask, gT); }
long EntryQT(int type)                  { return (type == OP_BUY) ? PT(Ask, gT) : PT(Bid, gT); }

// Q1/Q3: buffered, tick-normalised stop. BUY rounds down, SELL up. Returns false (reject) rather than tightening.
bool StructuralStopT(int type, long entryT, long swingT, double atrPrice, double T, double bufMult, double capMult,
                     long &slT, string &why)
{
   slT = 0;
   if (atrPrice <= 0) { why = "ATR_INVALID"; return false; }
   double d = Dir(type);
   double aT = atrPrice / T;
   double raw = (double)swingT - d * bufMult * aT;
   slT = (type == OP_BUY) ? FloorT(raw) : CeilT(raw);
   double dist = d * (double)(entryT - slT);
   if (d * (double)(entryT - swingT) <= 0) { why = "SWING_WRONG_SIDE"; return false; }
   if (dist <= 0)                          { why = "STOP_WRONG_SIDE"; return false; }
   if (dist > capMult * aT + TOL)          { why = "DISTANCE_OVER_CAP"; return false; }
   why = "OK";
   return true;
}

// Q2: opposing movement must be at least mult x ATR (inclusive), compared in ticks.
bool DispOk(long aT, long bT, double atrPrice, double T, double mult)
{
   return (double)MathAbs(aT - bT) >= mult * atrPrice / T - TOL;
}

// Section C: grossDown = max(0, d*(F-SL) + g + h) * lots * V, all distances in ticks, V = money per tick per lot.
double GrossDownMoney(int type, long fillT, long slT, double gTicks, double hTicks, double lots, double V)
{
   double x = Dir(type) * (double)(fillT - slT) + gTicks + hTicks;
   if (x < 0) x = 0;
   return x * lots * V;
}

// Daily headroom projection from the CURRENT exit quote to the stop.
double ProjectedDownMoney(int type, long exitQT, long slT, double gTicks, double lots, double V, double cost)
{
   double x = Dir(type) * (double)(exitQT - slT) + gTicks;
   if (x < 0) x = 0;
   return x * lots * V + cost;
}

bool   RiskGatePasses(double planned, double allow) { return planned <= allow + 0.000000001; }
double Headroom(double eq, double cash, double e0, double floorFrac) { return (eq - cash) - floorFrac * e0; }

// Q13. Returns a bit mask: 1 milestone, 2 ceiling halt, 4 cutoff halt, 8 invalid baseline.
int SessionEval(double equity, double cash, double e0, double mile, double ceil, double cut)
{
   if (e0 <= 0) return 8;
   double ret = ((equity - cash) - e0) / e0 * 100.0;
   int r = 0;
   if (ret >= mile - 0.000000001) r |= 1;
   if (ret >= ceil - 0.000000001) r |= 2;
   if (ret <= -cut + 0.000000001) r |= 4;
   return r;
}

// Q6: protection target is at least +protect from the actual fill (BUY rounds up, SELL down).
long ProtectTargetT(int type, long fillT, double protTicks)
{
   double raw = (double)fillT + Dir(type) * protTicks;
   return (type == OP_BUY) ? CeilT(raw) : FloorT(raw);
}

// Q4 Option C: cumulative target from the ORIGINAL base; BUY rounds down, SELL up (less protective direction).
long TrailStepsN(double highTicks, double trigTicks)
{
   if (highTicks <= 0 || trigTicks <= 0) return 0;
   return FloorT(highTicks / trigTicks);
}

long TrailTargetT(int type, long baseT, double stepTicks, long n)
{
   double raw = (double)baseT + Dir(type) * stepTicks * (double)n;
   return (type == OP_BUY) ? FloorT(raw) : CeilT(raw);
}

// True if candidate stop b is strictly more protective than a.
bool MoreProtT(int type, long a, long b) { return Dir(type) * (double)(b - a) > 0; }

// Hour-of-day window on broker server time. start > end wraps over midnight; start == end means an empty window.
bool InHourWindow(int hour, int startH, int endH)
{
   if (startH == endH) return false;
   if (startH < endH) return hour >= startH && hour < endH;
   return hour >= startH || hour < endH;
}

// Q11: polling schedule and the rule that elapsed time NEVER releases an intent.
int PollInterval(int elapsedSec) { return (elapsedSec < 30) ? 2 : 5; }

int IntentVerdict(int elapsedSec, bool definitiveReject, bool operatorProof, bool foundMatch)
{
   if (foundMatch) return 3;                 // 3 ADOPT
   if (definitiveReject || operatorProof) return 2;   // 2 CLEAR
   return (elapsedSec > 180) ? 1 : 0;        // 1 UNRESOLVED_ALERT, 0 UNRESOLVED. Never CLEAR on time alone.
}

// Persistence checksum (identical to checksum() in the Python model).
long Checksum(string s)
{
   long h = 7;
   int n = StringLen(s);
   for (int i = 0; i < n; i++) h = (h * 131 + (long)StringGetChar(s, i)) % 2147483629;
   return h;
}

//+------------------------------------------------------------------+
//| Self-tests: the same vectors as tests/p3_reference_model_v3.py    |
//+------------------------------------------------------------------+
int gTP = 0, gTF = 0;
void TC(string name, bool ok)
{
   if (ok) gTP++; else { gTF++; Print("P3V3: SELFTEST FAIL ", name); }
}

bool SelfTestsPass()
{
   gTP = 0; gTF = 0;
   double T = 0.01;
   long sl = 0; string why = "";
   // float defect fixed by integer ticks (spec E exact thresholds)
   TC("tick compare 4003.60-4002.00 >= 1.60", PT(4003.60, T) - PT(4002.00, T) >= PT(1.60, T));
   TC("tick compare 4005.40-4003.80 >= 1.60", PT(4005.40, T) - PT(4003.80, T) >= PT(1.60, T));
   TC("tick compare 4001.79-4000.20 < 1.60", PT(4001.79, T) - PT(4000.20, T) < PT(1.60, T));
   // acceptance 1: stop cap with ATR 3.00
   TC("A1 BUY swing 3995 reject", !StructuralStopT(OP_BUY, PT(4000, T), PT(3995, T), 3.0, T, 0.4, 2.0, sl, why) && why == "DISTANCE_OVER_CAP");
   TC("A1 BUY swing 3995.20 pass SL 3994.00", StructuralStopT(OP_BUY, PT(4000, T), PT(3995.20, T), 3.0, T, 0.4, 2.0, sl, why) && sl == PT(3994.00, T));
   TC("A1 SELL swing 4005 reject", !StructuralStopT(OP_SELL, PT(4000, T), PT(4005, T), 3.0, T, 0.4, 2.0, sl, why));
   TC("A1 SELL swing 4004.80 pass SL 4006.00", StructuralStopT(OP_SELL, PT(4000, T), PT(4004.80, T), 3.0, T, 0.4, 2.0, sl, why) && sl == PT(4006.00, T));
   TC("A1 wrong side", !StructuralStopT(OP_BUY, PT(4000, T), PT(4001, T), 3.0, T, 0.4, 2.0, sl, why) && why == "SWING_WRONG_SIDE");
   TC("A1 zero ATR", !StructuralStopT(OP_BUY, PT(4000, T), PT(3995, T), 0.0, T, 0.4, 2.0, sl, why));
   TC("A1 0.10 grid rounding over cap", !StructuralStopT(OP_BUY, PT(4000, 0.10), PT(3995.20, 0.10), 3.04, 0.10, 0.4, 2.0, sl, why));
   // acceptance 2: displacement 2.99 / 3.00 / 4.00 with ATR 3
   TC("A2 2.99 rejected", !DispOk(PT(4000.00, T), PT(4002.99, T), 3.0, T, 1.0));
   TC("A2 3.00 accepted", DispOk(PT(4000.00, T), PT(4003.00, T), 3.0, T, 1.0));
   TC("A2 4.00 accepted", DispOk(PT(4004.00, T), PT(4000.00, T), 3.0, T, 1.0));
   // acceptance 15: risk gate 101 / 100
   double rp = 20.0 + 30.0 + 45.0 + 6.0;
   TC("A15 101 rejected", !RiskGatePasses(rp, 0.01 * 10000));
   TC("A15 100 passes", RiskGatePasses(100.0, 0.01 * 10000));
   TC("C gross 0.04 lots 6.00 stop = 24", MathAbs(GrossDownMoney(OP_BUY, PT(4000, T), PT(3994, T), 0, 0, 0.04, 1.0) - 24.0) < 1e-9);
   TC("C gross with g=30 h=20 ticks", MathAbs(GrossDownMoney(OP_BUY, PT(4000, T), PT(3994, T), 30, 20, 0.04, 1.0) - 0.04 * 650.0) < 1e-9);
   TC("C profitable stop gross 0", GrossDownMoney(OP_BUY, PT(4000, T), PT(4001, T), 0, 0, 0.10, 1.0) == 0.0);
   TC("C P3 alone 0.10 lots 6.00 at 5000 rejected", !RiskGatePasses(GrossDownMoney(OP_BUY, PT(4000, T), PT(3994, T), 0, 0, 0.10, 1.0), 50.0));
   // headroom
   TC("H headroom 10000/10000", MathAbs(Headroom(10000, 0, 10000, 0.95) - 500.0) < 1e-9);
   TC("H headroom with deposit", MathAbs(Headroom(11000, 1000, 10000, 0.95) - 500.0) < 1e-9);
   TC("H projected 255 ticks x 0.04", MathAbs(ProjectedDownMoney(OP_BUY, PT(4003.00, T), PT(4000.45, T), 0, 0.04, 1.0, 0) - 10.2) < 1e-9);
   // acceptance 13: session
   TC("A13 11000 milestone only", SessionEval(11000, 0, 10000, 10, 20, 5) == 1);
   TC("A13 12000 ceiling", (SessionEval(12000, 0, 10000, 10, 20, 5) & 2) != 0);
   TC("A13 9500 cutoff", (SessionEval(9500, 0, 10000, 10, 20, 5) & 4) != 0);
   TC("A13 deposit adjusted", (SessionEval(13000, 1000, 10000, 10, 20, 5) & 2) != 0);
   TC("A13 9501 no halt", (SessionEval(9501, 0, 10000, 10, 20, 5) & 6) == 0);
   TC("A13 E0 invalid", SessionEval(100, 0, 0, 10, 20, 5) == 8);
   // protection / trailing timeline (spec E): R=4005.40 base 4004.05
   TC("E protect BUY fill 4000.20 -> 4000.45", ProtectTargetT(OP_BUY, PT(4000.20, T), 25) == PT(4000.45, T));
   TC("E protect SELL fill 3999.80 -> 3999.55", ProtectTargetT(OP_SELL, PT(3999.80, T), 25) == PT(3999.55, T));
   TC("E trail 4006.00 -> 4004.35", TrailTargetT(OP_BUY, PT(4004.05, T), 30, TrailStepsN(60, 60)) == PT(4004.35, T));
   TC("E trail 4006.60 -> 4004.65", TrailTargetT(OP_BUY, PT(4004.05, T), 30, TrailStepsN(120, 60)) == PT(4004.65, T));
   TC("E trail SELL 3994.00 -> 3995.65", TrailTargetT(OP_SELL, PT(3995.95, T), 30, TrailStepsN(60, 60)) == PT(3995.65, T));
   TC("A4 jump 1.80 = three steps", TrailStepsN(180, 60) == 3 && TrailStepsN(179, 60) == 2);
   TC("H2 non-representable BUY floor 4007", TrailTargetT(OP_BUY, 4000, 2.5, TrailStepsN(20, 6)) == 4007);
   TC("H2 non-representable SELL ceil 3993", TrailTargetT(OP_SELL, 4000, 2.5, TrailStepsN(20, 6)) == 3993);
   TC("never loosen compare", !MoreProtT(OP_BUY, 400050, 400025) && MoreProtT(OP_BUY, 400025, 400050) && MoreProtT(OP_SELL, 399950, 399925));
   // Q11 intent
   TC("A11 poll 2s then 5s", PollInterval(0) == 2 && PollInterval(29) == 2 && PollInterval(30) == 5 && PollInterval(500) == 5);
   TC("A11 181s never clears", IntentVerdict(181, false, false, false) == 1 && IntentVerdict(100000, false, false, false) != 2);
   TC("A11 fill at 181s adopted", IntentVerdict(181, false, false, true) == 3);
   TC("A11 definitive reject clears", IntentVerdict(5, true, false, false) == 2);
   TC("NY window 19-02 wraps", InHourWindow(19, 19, 2) && InHourWindow(23, 19, 2) && InHourWindow(0, 19, 2) && InHourWindow(1, 19, 2) && !InHourWindow(2, 19, 2) && !InHourWindow(18, 19, 2) && !InHourWindow(10, 19, 2));
   TC("hour window no wrap and empty", InHourWindow(15, 15, 19) && !InHourWindow(19, 15, 19) && !InHourWindow(5, 7, 7));
   // checksum cross-language constants (computed with the Python model)
   TC("checksum a|1", Checksum("a|1") == 17417547);
   TC("checksum GEN line", Checksum("GEN|1\nact|1.00000000") == 685331924);
   TC("checksum empty", Checksum("") == 7);
   Print("P3V3: SELFTEST ", (gTF == 0 ? "PASS" : "FAIL"), " (", gTP, " passed, ", gTF, " failed)");
   return gTF == 0;
}

//+------------------------------------------------------------------+
//| Durable state store (spec D, H2): in-memory key/value, persisted  |
//| to TWO alternating checksummed files, newest valid wins.          |
//| A crash while writing one slot leaves the other intact.           |
//+------------------------------------------------------------------+
string SK(string base, int st)  { return base + IntegerToString(st); }
int    KIdx(string n)           { for (int i = 0; i < gKC; i++) if (gKN[i] == n) return i; return NONE; }
bool   KHas(string n)           { return KIdx(n) >= 0; }
double GV(string n)             { int i = KIdx(n); return (i < 0) ? 0.0 : gKV[i]; }

void SV(string n, double v)
{
   int i = KIdx(n);
   if (i < 0)
   {
      if (gKC >= KMAX) { gPersistOk = false; Print("P3V3: state store is full, key ", n, " dropped. Entries are blocked."); return; }
      gKN[gKC] = n; gKV[gKC] = v; gKC++; gDirty = true;
   }
   else if (gKV[i] != v) { gKV[i] = v; gDirty = true; }
}

void KDel(string n)
{
   int i = KIdx(n);
   if (i < 0) return;
   gKN[i] = gKN[gKC - 1]; gKV[i] = gKV[gKC - 1]; gKC--; gDirty = true;
}

string SlotName(int s)    { return gNS + (s == 0 ? "_A.sav" : "_B.sav"); }
string ModeText()         { return gSim ? "SIM" : (IsTesting() ? "TEST" : "DEMO"); }
string Clean(string s)    { StringReplace(s, ",", ";"); StringReplace(s, "\n", " "); StringReplace(s, "\r", " "); return s; }

// 0 = missing, 1 = valid, 2 = corrupt
int LoadSlot(string fn, long &gen, string &nm[], double &vl[], int &cnt)
{
   gen = 0; cnt = 0;
   if (!FileIsExist(fn)) return 0;
   int h = FileOpen(fn, FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if (h == INVALID_HANDLE) return 2;
   string body = "";
   long chk = -1;
   bool first = true, sawChk = false, bad = false;
   while (!FileIsEnding(h))
   {
      string ln = FileReadString(h);
      StringReplace(ln, "\r", "");
      if (StringLen(ln) == 0) continue;
      if (StringSubstr(ln, 0, 5) == "#CHK|") { chk = StringToInteger(StringSubstr(ln, 5)); sawChk = true; break; }
      if (first) { body = ln; first = false; } else body = body + "\n" + ln;
      string p[];
      int k = StringSplit(ln, '|', p);
      if (k != 2) { bad = true; continue; }
      if (p[0] == "GEN") gen = StringToInteger(p[1]);
      else if (cnt < KMAX) { nm[cnt] = p[0]; vl[cnt] = StringToDouble(p[1]); cnt++; }
   }
   FileClose(h);
   if (bad || !sawChk || gen <= 0 || Checksum(body) != chk) return 2;
   return 1;
}

// Loads the newest valid slot. Sets gPersistCorrupt if files exist but none is valid.
void KLoad()
{
   gKC = 0; gGen = 0; gDirty = false; gPersistCorrupt = false;
   string nA[KMAX], nB[KMAX];
   double vA[KMAX], vB[KMAX];
   long gA = 0, gB = 0;
   int cA = 0, cB = 0;
   int rA = LoadSlot(SlotName(0), gA, nA, vA, cA);
   int rB = LoadSlot(SlotName(1), gB, nB, vB, cB);
   if (rA == 1 && (rB != 1 || gA >= gB))
   {
      for (int i = 0; i < cA; i++) { gKN[i] = nA[i]; gKV[i] = vA[i]; }
      gKC = cA; gGen = gA;
   }
   else if (rB == 1)
   {
      for (int j = 0; j < cB; j++) { gKN[j] = nB[j]; gKV[j] = vB[j]; }
      gKC = cB; gGen = gB;
   }
   else if (rA == 2 || rB == 2)
   {
      gPersistCorrupt = true;
      Print("P3V3: STATE FILES ARE CORRUPT (slot A ", rA, ", slot B ", rB, "). Entries are prohibited. Broker stops stay in place.");
   }
}

// Value of one key in another namespace (used to refuse a mode switch while the other mode is not flat).
double PeekKey(string ns, string key)
{
   string nA[KMAX], nB[KMAX];
   double vA[KMAX], vB[KMAX];
   long gA = 0, gB = 0;
   int cA = 0, cB = 0;
   int rA = LoadSlot(ns + "_A.sav", gA, nA, vA, cA);
   int rB = LoadSlot(ns + "_B.sav", gB, nB, vB, cB);
   if (rA == 1 && (rB != 1 || gA >= gB)) { for (int i = 0; i < cA; i++) if (nA[i] == key) return vA[i]; }
   else if (rB == 1)                     { for (int j = 0; j < cB; j++) if (nB[j] == key) return vB[j]; }
   return 0.0;
}

bool KSave(bool force = false)
{
   if (!force && !gDirty) return true;
   long ng = gGen + 1;
   string body = "GEN|" + IntegerToString(ng);
   for (int i = 0; i < gKC; i++) body = body + "\n" + gKN[i] + "|" + DoubleToString(gKV[i], 8);
   string fn = SlotName((int)(ng % 2));
   int h = FileOpen(fn, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ);
   if (h == INVALID_HANDLE) { gPersistOk = false; Print("P3V3: CANNOT WRITE STATE FILE ", fn, ". Error ", GetLastError()); return false; }
   FileWriteString(h, body + "\n#CHK|" + IntegerToString(Checksum(body)) + "\n");
   FileFlush(h);
   FileClose(h);
   gGen = ng; gDirty = false; gPersistOk = true;
   return true;
}

// Persist BEFORE an external side effect. critical = read the slot back and verify its checksum.
bool Persist(bool critical = false)
{
   if (!KSave(critical)) return false;
   if (!critical) return true;
   string nm[KMAX]; double vl[KMAX]; long g = 0; int c = 0;
   int r = LoadSlot(SlotName((int)(gGen % 2)), g, nm, vl, c);
   if (r != 1 || g != gGen) { gPersistOk = false; Print("P3V3: state read-back verification FAILED"); return false; }
   return true;
}

void Journal(string line)
{
   int h = FileOpen(gNS + "_journal.log", FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if (h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   FileWriteString(h, TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + "|" + line + "\r\n");
   FileFlush(h);
   FileClose(h);
}

//+------------------------------------------------------------------+
//| Terminal lock (spec D, H2). One EA instance per account+magic.    |
//| A terminal global cannot coordinate two VPSs: that stays an       |
//| OPERATIONAL rule.                                                 |
//+------------------------------------------------------------------+
string LockName()  { return "P3V3LOCK_" + ModeText() + "_" + IntegerToString(AccountNumber()) + "_" + IntegerToString(MagicNumber); }
double ChartCode() { return (double)(ChartID() % 100000000) + 1.0; }

bool ChartCodeAlive(double code)
{
   long c = ChartFirst();
   while (c >= 0)
   {
      if ((double)(c % 100000000) + 1.0 == code && c != ChartID()) return true;
      c = ChartNext(c);
   }
   return false;
}

bool AcquireLock()
{
   if (IsTesting()) { gLockHeld = true; return true; }
   string n = LockName();
   gMyChartCode = ChartCode();
   if (!GlobalVariableCheck(n)) GlobalVariableSet(n, 0);
   double cur = GlobalVariableGet(n);
   if (cur == 0)
   {
      if (GlobalVariableSetOnCondition(n, gMyChartCode, 0)) { gLockHeld = true; return true; }
      return false;
   }
   if (cur == gMyChartCode) { gLockHeld = true; return true; }
   if (ChartCodeAlive(cur))
   {
      Alert("P3V3: another chart in this terminal already runs this EA (lock ", n, "). Only ONE instance may run per account.");
      return false;
   }
   if (OperatorReleaseLock)
   {
      GlobalVariableSet(n, gMyChartCode);
      gLockHeld = true;
      Print("P3V3: lock taken over by operator release (the previous owner chart no longer exists).");
      return true;
   }
   Alert("P3V3: a stale lock exists (owner chart gone, probably after a crash). Verify no other terminal runs this EA, then set OperatorReleaseLock = true once.");
   return false;
}

void ReleaseLock()
{
   if (IsTesting() || !gLockHeld) return;
   GlobalVariableSetOnCondition(LockName(), 0, gMyChartCode);
   gLockHeld = false;
}

//+------------------------------------------------------------------+
//| Logging (spec G): broker AND UTC time, no credentials ever        |
//+------------------------------------------------------------------+
string TStr(datetime t) { return TimeToString(t, TIME_DATE | TIME_SECONDS); }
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

void LogEvent(string kind, int stage, int ticket, double price, double sl, string note)
{
   if (!WriteCsvLogs) return;
   string fn = "P3V3_" + IntegerToString(AccountNumber()) + "_events.csv";
   int h = FileOpen(fn, FILE_READ | FILE_WRITE | FILE_CSV | FILE_SHARE_READ | FILE_SHARE_WRITE, ',');
   if (h == INVALID_HANDLE) return;
   if (FileSize(h) == 0) FileWrite(h, "time_broker", "time_utc", "gmt_offset_s", "mode", "sid", "state", "kind", "stage", "ticket", "price", "sl", "note");
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, TStr(TimeCurrent()), TStr(TimeGMT()), (int)(TimeCurrent() - TimeGMT()), ModeText(), (long)GV("sid"), StateName(gState), kind, stage, ticket,
             DoubleToString(price, Digits), DoubleToString(sl, Digits), Clean(note));
   FileClose(h);
}

void Reject(string why)
{
   gStatus = why;
   if (why != gLastReason || TimeCurrent() - gLastReasonTime >= 300)
   {
      Print("P3V3: ", why);
      LogEvent("REJECT", 0, 0, Bid, 0, why);
      gLastReason = why;
      gLastReasonTime = TimeCurrent();
   }
}

void Notify(string msg)
{
   Print("P3V3: OPERATOR NOTICE: ", msg);
   LogEvent("NOTIFY", 0, 0, Bid, 0, msg);
   if (msg == gLastNotifyMsg && TimeCurrent() - gLastNotifyT < 600) return;
   gLastNotifyMsg = msg;
   gLastNotifyT = TimeCurrent();
   Alert("P3V3: ", msg);
   if (PushNotifications && !IsTesting()) SendNotification("P3V3: " + StringSubstr(msg, 0, 230));
}

void EnterExecutionError(string why)
{
   if (GV("err") > 0) { Print("P3V3: (error already latched) ", why); return; }
   SV("err", 1);
   SV("errt", (double)TimeCurrent());
   Persist(true);
   Print("P3V3: EXECUTION_ERROR: ", why);
   LogEvent("EXEC_ERROR", 0, 0, Bid, 0, why);
   Journal("EXEC_ERROR " + why);
   Notify("EXECUTION ERROR: " + why + ". New entries are suspended until you check the account and acknowledge.");
}

//+------------------------------------------------------------------+
//| Broker specification and quote engine (spec C, H2)                |
//+------------------------------------------------------------------+
double TickValueMoney()  { return MarketInfo(Symbol(), MODE_TICKVALUE); }
double ContractSize()    { return MarketInfo(Symbol(), MODE_LOTSIZE); }
double MinStopDist()     { return MathMax(MarketInfo(Symbol(), MODE_STOPLEVEL), MarketInfo(Symbol(), MODE_FREEZELEVEL)) * Point; }
double SpecSignature()
{
   return MarketInfo(Symbol(), MODE_TICKSIZE) * 1000000.0 + TickValueMoney() * 1000.0 + MarketInfo(Symbol(), MODE_MINLOT) * 7.0 +
          MarketInfo(Symbol(), MODE_LOTSTEP) * 13.0 + MarketInfo(Symbol(), MODE_STOPLEVEL) * 17.0 + MarketInfo(Symbol(), MODE_FREEZELEVEL) * 19.0;
}

// Fills gT and gV only from consistent data. Anything odd = false = fail closed.
bool LoadSpec(string &why)
{
   double ts = MarketInfo(Symbol(), MODE_TICKSIZE);
   double tv = TickValueMoney();
   if (Digits <= 0 || Point <= 0)    { why = "invalid symbol digits or point"; return false; }
   if (ts <= 0 || tv <= 0)           { why = "the broker did not provide tick size or tick value"; return false; }
   if (ts < Point * 0.999)           { why = "tick size is smaller than the point: the broker reports it in points, which this build will not guess"; return false; }
   if (MathAbs(MathRound(ts / Point) * Point - ts) > Point * 0.000001) { why = "tick size is not a whole number of points"; return false; }
   if (ts > 0.25)                    { why = "tick size is too coarse for the 0.30 / 0.60 / 0.25 step distances"; return false; }
   if (ContractSize() <= 0)          { why = "the broker did not provide a contract size"; return false; }
   gT = ts;
   gV = tv;
   return true;
}

void LogBrokerSpecs()
{
   RefreshRates();
   Print("P3V3: BROKER SPEC ", Symbol(), ": digits ", Digits, ", point ", DoubleToString(Point, Digits), ", tick size ", DoubleToString(MarketInfo(Symbol(), MODE_TICKSIZE), Digits),
         ", tick value ", DoubleToString(TickValueMoney(), 5), ", contract size ", DoubleToString(ContractSize(), 2),
         ", min/max/step lot ", DoubleToString(MarketInfo(Symbol(), MODE_MINLOT), 2), "/", DoubleToString(MarketInfo(Symbol(), MODE_MAXLOT), 2), "/", DoubleToString(MarketInfo(Symbol(), MODE_LOTSTEP), 2),
         ", margin per lot ", DoubleToString(MarketInfo(Symbol(), MODE_MARGINREQUIRED), 2), ", stop level ", DoubleToString(MarketInfo(Symbol(), MODE_STOPLEVEL), 0),
         " pts, freeze level ", DoubleToString(MarketInfo(Symbol(), MODE_FREEZELEVEL), 0), " pts, spread ", DoubleToString(Ask - Bid, 2),
         ", stop-out mode ", AccountStopoutMode(), " level ", AccountStopoutLevel(), ", leverage 1:", AccountLeverage(), ", currency ", AccountCurrency(),
         ", symbol trading ", (MarketInfo(Symbol(), MODE_TRADEALLOWED) != 0 ? "allowed" : "NOT allowed"), ", terminal trading ", (IsTradeAllowed() ? "allowed" : "NOT allowed"));
   double expect = ContractSize() * MarketInfo(Symbol(), MODE_TICKSIZE);
   if (AccountCurrency() == "USD" && expect > 0 && MathAbs(TickValueMoney() - expect) / expect > 0.01)
      Print("P3V3: WARNING tick value ", DoubleToString(TickValueMoney(), 5), " differs from contract size x tick size (", DoubleToString(expect, 5),
            "). Verify against the broker contract specification and a demo statement before any demo order.");
   if (AccountCurrency() != "USD")
      Print("P3V3: WARNING account currency is ", AccountCurrency(), ". Money uses the broker tick value; add a conversion reserve to the risk reserves before demo orders.");
   double room = TriggerDollars - ProtectDollars;
   if (MinStopDist() > room)
      Print("P3V3: WARNING the broker's minimum stop distance (", DoubleToString(MinStopDist(), 2), ") exceeds the room between trigger and protection (", DoubleToString(room, 2),
            "). Each stage will WAIT until the stop is legal; nothing is loosened.");
}

datetime gLastQT = 0;
void NoteTick()
{
   RefreshRates();
   datetime qt = (datetime)MarketInfo(Symbol(), MODE_TIME);
   if (!gSawTick || Bid != gLastBid || Ask != gLastAsk || qt != gLastQT)
   {
      gLastBid = Bid; gLastAsk = Ask; gLastQT = qt;
      gTickMono = GetTickCount();
      gSawTick = true;
   }
   gLastSrv = TimeCurrent();
}

// Section D: monotonic elapsed time since a NEWLY OBSERVED tick. After a restart a fresh tick is required.
string QuoteReason()
{
   if (!(Bid > 0 && Ask > 0)) return "STALE_QUOTE";
   if (Ask < Bid)             return "STALE_QUOTE";
   if (IsTesting()) return "OK";
   if (!IsConnected()) return "STALE_QUOTE";
   if (MarketInfo(Symbol(), MODE_TRADEALLOWED) == 0) return "MARKET_CLOSED";
   if (!gSawTick) return "STALE_QUOTE";
   uint age = GetTickCount() - gTickMono;
   if (age > (uint)QuoteMaxAgeSeconds * 1000) return "STALE_QUOTE";
   return "OK";
}

bool LotOk(double lots)
{
   double step = MarketInfo(Symbol(), MODE_LOTSTEP);
   double mn = MarketInfo(Symbol(), MODE_MINLOT), mx = MarketInfo(Symbol(), MODE_MAXLOT);
   return !(step <= 0 || lots < mn - 1e-9 || lots > mx + 1e-9 || MathAbs(MathRound(lots / step) * step - lots) > 1e-9);
}

//+------------------------------------------------------------------+
//| Broker layer: real orders or an ISOLATED paper ledger             |
//+------------------------------------------------------------------+
string PK(int t, string f) { return "pp" + IntegerToString(t) + "_" + f; }

void ClearPos(PosInfo &p)
{
   p.ticket = 0; p.type = 0; p.lots = 0; p.open = 0; p.sl = 0; p.closed = false; p.closePx = 0;
   p.gross = 0; p.commission = 0; p.swap = 0; p.pnl = 0; p.openT = 0; p.closeT = 0; p.comment = "";
}

bool PaperGet(int t, PosInfo &p)
{
   ClearPos(p);
   if (!KHas(PK(t, "type"))) return false;
   p.ticket = t;
   p.type = (int)GV(PK(t, "type"));
   p.lots = GV(PK(t, "lots"));
   p.open = GV(PK(t, "open"));
   p.sl = GV(PK(t, "sl"));
   p.closed = GV(PK(t, "closed")) > 0;
   p.closePx = GV(PK(t, "closepx"));
   p.commission = GV(PK(t, "comm"));
   p.gross = GV(PK(t, "gross"));
   p.swap = 0;
   p.pnl = p.gross + p.commission;
   p.openT = (datetime)GV(PK(t, "opent"));
   p.closeT = (datetime)GV(PK(t, "closet"));
   p.comment = "P3S" + IntegerToString((int)GV(PK(t, "stage")));
   return true;
}

bool GetPos(int ticket, PosInfo &p)
{
   ClearPos(p);
   if (ticket <= 0) return false;
   if (gSim) return PaperGet(ticket, p);
   if (!OrderSelect(ticket, SELECT_BY_TICKET)) return false;
   p.ticket = ticket;
   p.type = OrderType();
   p.lots = OrderLots();
   p.open = OrderOpenPrice();
   p.sl = OrderStopLoss();
   p.closed = OrderCloseTime() > 0;
   p.closePx = OrderClosePrice();
   p.gross = OrderProfit();
   p.commission = OrderCommission();
   p.swap = OrderSwap();
   p.pnl = p.gross + p.swap + p.commission;
   p.openT = OrderOpenTime();
   p.closeT = OrderCloseTime();
   p.comment = OrderComment();
   return true;
}

double MoneyTicks(double ticks, double lots) { return ticks * lots * gV; }

int PaperOpen(int type, double lots, double price, double sl, int stage)
{
   int cnt = (int)GV("pcnt") + 1;
   SV("pcnt", cnt);
   int t = 900000000 + cnt;
   SV(PK(t, "type"), type);
   SV(PK(t, "lots"), lots);
   SV(PK(t, "open"), price);
   SV(PK(t, "sl"), sl);
   SV(PK(t, "closed"), 0);
   SV(PK(t, "closepx"), 0);
   SV(PK(t, "comm"), -lots * CommissionPerLotRT);
   SV(PK(t, "gross"), 0);
   SV(PK(t, "opent"), (double)TimeCurrent());
   SV(PK(t, "closet"), 0);
   SV(PK(t, "stage"), stage);
   return t;
}

void PaperClose(int t, double price)
{
   PosInfo p;
   if (!PaperGet(t, p) || p.closed) return;
   double movT = Dir(p.type) * (double)(PT(price, gT) - PT(p.open, gT));
   double gross = MoneyTicks(movT, p.lots);
   SV(PK(t, "closed"), 1);
   SV(PK(t, "closepx"), price);
   SV(PK(t, "gross"), gross);
   SV(PK(t, "closet"), (double)TimeCurrent());
   SV("pbal", GV("pbal") + gross + p.commission);
}

void PaperPurge(int t)
{
   string f[] = {"type", "lots", "open", "sl", "closed", "closepx", "comm", "gross", "opent", "closet", "stage"};
   for (int i = 0; i < ArraySize(f); i++) KDel(PK(t, f[i]));
}

// Paper stop model (spec H2): trigger on Bid (BUY) / Ask (SELL); fill at the FIRST EXECUTABLE quote plus modelled adverse slippage.
void PaperTick()
{
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      PosInfo p;
      if (t <= 0 || !PaperGet(t, p) || p.closed || p.sl == 0) continue;
      long slT = PT(p.sl, gT);
      if (p.type == OP_BUY  && PT(Bid, gT) <= slT) PaperClose(t, Bid - SimStopSlippage);
      if (p.type == OP_SELL && PT(Ask, gT) >= slT) PaperClose(t, Ask + SimStopSlippage);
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
      long q = (p.type == OP_BUY) ? PT(Bid, gT) : PT(Ask, gT);
      sum += MoneyTicks(Dir(p.type) * (double)(q - PT(p.open, gT)), p.lots) + p.commission;
   }
   return sum;
}

double Bal() { return gSim ? GV("pbal") : AccountBalance(); }
double Eq()  { return gSim ? GV("pbal") + PaperFloating() : AccountEquity(); }

bool UncertainError(int err)
{
   // Anything not provably a clean broker rejection is treated as UNCERTAIN (fail closed).
   return !(err == 129 || err == 130 || err == 131 || err == 132 || err == 133 || err == 134 || err == 135 || err == 136 ||
            err == 138 || err == 139 || err == 140 || err == 145);
}

string PendingKindText(int k) { return k == 1 ? "MODIFY" : (k == 2 ? "CLOSE" : "NONE"); }

// Write-ahead record of an order action, persisted BEFORE the broker is touched (spec H2).
void PendingSet(int ticket, int kind, long targetT, long priorT)
{
   SV("pa_t", ticket); SV("pa_k", kind); SV("pa_tg", (double)targetT); SV("pa_pr", (double)priorT); SV("pa_ts", (double)TimeCurrent());
   Persist(true);
   Journal("PENDING " + PendingKindText(kind) + " ticket " + IntegerToString(ticket) + " target " + IntegerToString((int)targetT) + " prior " + IntegerToString((int)priorT));
}

void PendingClear()
{
   if (GV("pa_t") <= 0) return;
   SV("pa_t", 0); SV("pa_k", 0); SV("pa_tg", 0); SV("pa_pr", 0); SV("pa_ts", 0);
}

int BrokerOpen(int type, double lots, double price, double sl, int stage, long nonce, int &err)
{
   err = 0;
   if (gSim) return PaperOpen(type, lots, price, sl, stage);
   ResetLastError();
   string cm = "P3S" + IntegerToString(stage) + "N" + IntegerToString(nonce);
   int t = OrderSend(Symbol(), type, lots, price, SlippagePoints, sl, 0, cm, MagicNumber, 0, type == OP_BUY ? clrBlue : clrRed);
   if (t < 0) err = GetLastError();
   return t;
}

// Returns true only if the call was accepted. The caller verifies the ACTUAL stop afterwards.
bool BrokerModify(int t, long newSlT, int &err)
{
   err = 0;
   PosInfo p;
   if (!GetPos(t, p) || p.closed) { err = -1; return false; }
   double newSL = NormalizeDouble(TPx(newSlT, gT), Digits);
   if (gSim) { SV(PK(t, "sl"), newSL); return true; }
   PendingSet(t, 1, newSlT, PT(p.sl, gT));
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
   double px = (p.type == OP_BUY) ? Bid : Ask;
   if (gSim) { PaperClose(t, px); return true; }
   PendingSet(t, 2, 0, PT(p.sl, gT));
   if (!OrderSelect(t, SELECT_BY_TICKET)) return false;
   ResetLastError();
   if (!OrderClose(t, OrderLots(), px, SlippagePoints, clrWhite))
   {
      Print("P3V3: close failed on ticket ", t, ". Error ", GetLastError());
      return false;
   }
   return true;
}

bool Ours() { return OrderSymbol() == Symbol() && OrderMagicNumber() == MagicNumber; }

int CountOwnedOpen()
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
//| Structure (Q2): confirmation-time swings, integer ticks           |
//+------------------------------------------------------------------+
// ATR(14) of the PRIMARY timeframe known at the moment a pivot is confirmed (latest primary bar closed by then).
double AtrAtConfirm(ENUM_TIMEFRAMES tf, int c)
{
   datetime closeT = iTime(Symbol(), tf, c) + PeriodSeconds(tf);
   int sh = iBarShift(Symbol(), StructTF, closeT - PeriodSeconds(StructTF), false);
   if (sh < 0) return 0;
   return iATR(Symbol(), StructTF, ATRPeriod, sh);
}

void SwPush(SwingSet &S, int typ, long pT, datetime piv, datetime conf, double atr, bool alt)
{
   if (S.n >= SWMAX)
   {
      for (int i = 1; i < SWMAX; i++)
      {
         S.typ[i - 1] = S.typ[i]; S.pT[i - 1] = S.pT[i]; S.piv[i - 1] = S.piv[i]; S.conf[i - 1] = S.conf[i]; S.atr[i - 1] = S.atr[i]; S.alt[i - 1] = S.alt[i];
      }
      S.n = SWMAX - 1;
   }
   S.typ[S.n] = typ; S.pT[S.n] = pT; S.piv[S.n] = piv; S.conf[S.n] = conf; S.atr[S.n] = atr; S.alt[S.n] = alt;
   S.n++;
}

void SwLog(string tag, int typ, long pT, datetime piv, string verdict)
{
   if (!LogSwings) return;
   string line = tag + (typ > 0 ? " HIGH " : " LOW ") + TimeToString(piv, TIME_DATE | TIME_MINUTES) + " at " + DoubleToString(TPx(pT, gT), 2) + " " + verdict;
   if (line == gLastSwingLog) return;
   gLastSwingLog = line;
   Print("P3V3: swing ", line);
   LogEvent("SWING", 0, 0, TPx(pT, gT), 0, line);
}

void SwConsider(SwingSet &S, string tag, int typ, long pT, datetime piv, datetime conf, double atr, bool latest)
{
   if (S.n == 0) { SwPush(S, typ, pT, piv, conf, atr, true); if (latest) SwLog(tag, typ, pT, piv, "ACCEPTED first anchor"); return; }
   int last = S.n - 1;
   if (S.typ[last] != typ)
   {
      if (DispOk(pT, S.pT[last], atr, gT, DisplacementATRMult)) { SwPush(S, typ, pT, piv, conf, atr, true); if (latest) SwLog(tag, typ, pT, piv, "ACCEPTED alternating"); }
      else if (latest) SwLog(tag, typ, pT, piv, "REJECTED displacement too small (anchor unchanged)");
      return;
   }
   bool more = (typ > 0) ? (pT > S.pT[last]) : (pT < S.pT[last]);
   if (!more) return;
   if (S.n >= 2 && !DispOk(pT, S.pT[S.n - 2], atr, gT, DisplacementATRMult))
   {
      if (latest) SwLog(tag, typ, pT, piv, "REJECTED replacement fails displacement");
      return;
   }
   S.pT[last] = pT; S.piv[last] = piv; S.conf[last] = conf; S.atr[last] = atr; S.alt[last] = false;
   if (latest) SwLog(tag, typ, pT, piv, "REPLACED more extreme same-type swing");
}

// Replays the history chronologically at confirmation time. Identical to live processing (acceptance 2).
void BuildSwings(ENUM_TIMEFRAMES tf, string tag, SwingSet &S)
{
   S.n = 0; S.dir = 0; S.ok = false;
   if (iBars(Symbol(), tf) < LookbackBars + 8 || iBars(Symbol(), StructTF) < LookbackBars + 8) return;
   long cl[];
   ArrayResize(cl, LookbackBars + 8);
   for (int s = 1; s <= LookbackBars + 6; s++) cl[s] = PT(iClose(Symbol(), tf, s), gT);
   for (int c = LookbackBars; c >= 1; c--)
   {
      long pv = cl[c + 2];
      bool hi = pv > cl[c] && pv > cl[c + 1] && pv > cl[c + 3] && pv > cl[c + 4];
      bool lo = pv < cl[c] && pv < cl[c + 1] && pv < cl[c + 3] && pv < cl[c + 4];
      if (!hi && !lo) continue;
      double atr = AtrAtConfirm(tf, c);
      if (atr <= 0) continue;
      datetime conf = iTime(Symbol(), tf, c) + PeriodSeconds(tf);
      SwConsider(S, tag, hi ? 1 : -1, pv, iTime(Symbol(), tf, c + 2), conf, atr, c <= 1);
   }
   long h1 = 0, h2 = 0, l1 = 0, l2 = 0;
   int ch = 0, cl2 = 0;
   for (int i = S.n - 1; i >= 0; i--)
   {
      if (S.typ[i] > 0) { if (ch == 0) h1 = S.pT[i]; else if (ch == 1) h2 = S.pT[i]; ch++; }
      else              { if (cl2 == 0) l1 = S.pT[i]; else if (cl2 == 1) l2 = S.pT[i]; cl2++; }
   }
   S.ok = true;
   if (ch >= 2 && cl2 >= 2)
   {
      double step = TrendStepATRMult * gAtr / gT;
      if ((double)(h1 - h2) > step && (double)(l1 - l2) > step)      S.dir = 1;
      else if ((double)(h2 - h1) > step && (double)(l2 - l1) > step) S.dir = -1;
   }
}

int LastSwingIdx(SwingSet &S, int typ)
{
   for (int i = S.n - 1; i >= 0; i--) if (S.typ[i] == typ) return i;
   return NONE;
}

void RefreshStructure()
{
   gAtr = iATR(Symbol(), StructTF, ATRPeriod, 1);
   datetime b15 = iTime(Symbol(), StructTF, 0);
   if (b15 != gBar15)
   {
      gBar15 = b15;
      BuildSwings(StructTF, "M15", gS15);
      Print("P3V3: structure M15 ", gS15.dir, " (", gS15.n, " swings), H1 ", gS1H.dir, ", ATR ", DoubleToString(gAtr, 2));
   }
   datetime bh = iTime(Symbol(), ConfirmTF, 0);
   if (bh != gBar1H)
   {
      gBar1H = bh;
      BuildSwings(ConfirmTF, "H1", gS1H);
   }
}

string DirText(int d) { return d > 0 ? "UP" : (d < 0 ? "DOWN" : "SIDEWAYS"); }
bool TrendEligible(int type)
{
   int ds = (type == OP_BUY) ? 1 : -1;
   return gS15.ok && gS1H.ok && gS15.dir == ds && gS1H.dir == ds && gAtr > 0;
}

// Q8: after a finished sequence a NEW alternating M15 swing confirmed strictly after the finish is required.
bool FreshAfterFinish()
{
   datetime fin = (datetime)GV("finT");
   if (fin <= 0) return true;
   for (int i = 0; i < gS15.n; i++) if (gS15.alt[i] && gS15.conf[i] > fin) return true;
   return false;
}

//+------------------------------------------------------------------+
//| Session (Q7, Q13): broker server day, adjusted equity, halts      |
//+------------------------------------------------------------------+
datetime BrokerDay() { return (datetime)(TimeCurrent() - TimeCurrent() % 86400); }

// Net external cash flow since `since`. Real accounts: balance operations in history. Unknown classes suspend additions.
double CashSince(datetime since)
{
   if (gSim) return GV("simcash");
   if (TimeCurrent() - (datetime)GV("cash_t") < 60 && GV("cash_t") > 0) return GV("cash");
   double sum = 0;
   bool unk = false;
   int total = OrdersHistoryTotal();
   for (int i = total - 1; i >= 0 && i >= total - 400; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY)) continue;
      int ty = OrderType();
      if (OrderCloseTime() < since) continue;
      if (ty == 6) sum += OrderProfit();          // OP_BALANCE: deposit / withdrawal
      else if (ty == 7) unk = true;               // credit: classification unknown
   }
   SV("cash", sum);
   SV("cash_t", (double)TimeCurrent());
   SV("cashunk", unk ? 1 : 0);
   return sum;
}

bool CloseAllOwned(string why, int code);

void LatchExit(int code, string why)
{
   if (GV("exitp") > 0) return;
   SV("exitp", code);
   SV("exitt", (double)TimeCurrent());
   Persist(true);                               // exit intent is durable BEFORE any close is sent
   Print("P3V3: EXIT LATCHED (", code, "): ", why);
   LogEvent("EXIT_LATCH", 0, 0, Bid, 0, why);
   Journal("EXIT_LATCH " + IntegerToString(code) + " " + why);
}

void UpdateSession()
{
   datetime day = BrokerDay();
   if ((datetime)GV("sday") != day)
   {
      bool first = GV("sday") <= 0;
      bool reliable = IsTesting() || QuoteReason() == "OK";
      if (!reliable) { gStatus = "Waiting for a reliable first observation of the new broker day."; return; }
      if (GV("exitp") > 0 && !first)
      {
         gStatus = "A previous-day exit obligation is still being settled; the new day starts after it completes.";
      }
      else
      {
         bool delayed = (TimeCurrent() - day) > 60;
         SV("sday", (double)day);
         SV("e0", Eq());
         SV("e0b", Bal());
         SV("e0t", (double)TimeCurrent());
         SV("e0flag", first ? 1 : (delayed ? 2 : 0));       // 1 partial session (mid-day attach), 2 delayed snapshot
         SV("sbase", (double)TimeCurrent());
         SV("cash", 0); SV("cash_t", 0); SV("cashunk", 0);
         SV("halt", 0); SV("mile", 0);
         gObserveUntil = TimeCurrent() + ObservationMinutes * 60;
         Persist(true);
         Print("P3V3: new broker day ", TimeToString(day, TIME_DATE), ". E0 equity ", DoubleToString(Eq(), 2), " balance ", DoubleToString(Bal(), 2),
               (first ? " [PARTIAL SESSION: attached mid-day]" : (delayed ? " [DELAYED SNAPSHOT]" : "")), ". Observing until ", TimeToString(gObserveUntil, TIME_MINUTES));
         LogEvent("SESSION", 0, 0, Bid, 0, "E0 " + DoubleToString(Eq(), 2) + " flag " + IntegerToString((int)GV("e0flag")));
      }
   }
   if (GV("e0") <= 0) return;

   double cash = CashSince((datetime)GV("sbase"));
   int r = SessionEval(Eq(), cash, GV("e0"), ProfitMilestonePercent, ProfitCeilingPercent, DailyLossCutoffPercent);
   if ((r & 6) != 0 && GV("halt") <= 0)
   {
      string why = ((r & 2) != 0) ? "profit ceiling" : "loss cutoff";
      SV("halt", 1);
      LatchExit(((r & 2) != 0) ? EXIT_CEIL : EXIT_CUT, "session " + why + ", adjusted equity " + DoubleToString(Eq() - cash, 2) + " vs E0 " + DoubleToString(GV("e0"), 2));
      Notify("Session halted: " + why + ". All owned positions are being closed.");
   }
   else if ((r & 1) != 0 && GV("mile") <= 0)
   {
      SV("mile", 1);
      Print("P3V3: session milestone reached. Continuing only if every rule still allows it.");
      LogEvent("MILESTONE", 0, 0, Bid, 0, "adjusted equity " + DoubleToString(Eq() - cash, 2));
   }
}

//+------------------------------------------------------------------+
//| Position helpers                                                  |
//+------------------------------------------------------------------+
long StopTOf(int t)  { PosInfo p; return (GetPos(t, p) && p.sl != 0) ? PT(p.sl, gT) : 0; }
long FillTOf(int t)  { PosInfo p; return GetPos(t, p) ? PT(p.open, gT) : 0; }
double LotsOfStage(int stage) { return stage == 1 ? Lots1 : (stage == 2 ? Lots2 : Lots3); }

//+------------------------------------------------------------------+
//| Risk, headroom and margin (spec C)                                |
//+------------------------------------------------------------------+
double GTicks() { return ExitSlippageReserve / gT; }
double HTicks() { return EntrySlippageReserve / gT; }
double CostReserve(double lots) { return lots * (CommissionPerLotRT + FinancingReservePerLot); }

// Planned risk of everything that already exists (no proposed order).
double PlannedRiskExisting(string &detail)
{
   double closedLoss = GV("closedloss");
   double openSum = 0;
   for (int st = 1; st <= 3; st++)
   {
      PosInfo p;
      if (!GetPos((int)GV(SK("t", st)), p) || p.closed) continue;
      if (p.sl == 0) { openSum += 1e9; continue; }                     // unprotected: unknown loss, blocks everything
      openSum += GrossDownMoney(p.type, PT(p.open, gT), PT(p.sl, gT), GTicks(), 0, p.lots, gV) + CostReserve(p.lots) + MathMax(0.0, -p.swap);
   }
   double other = (GV("req") > 0) ? GV("req_risk") : 0.0;              // unresolved intent keeps its full worst case reserved
   detail = "closed losses " + DoubleToString(closedLoss, 2) + " + open " + DoubleToString(openSum, 2) + " + unresolved reserve " + DoubleToString(other, 2);
   return closedLoss + openSum + other;
}

// Headroom projection from the CURRENT quote for all existing positions.
double ProjectedExisting()
{
   double sum = 0;
   for (int st = 1; st <= 3; st++)
   {
      PosInfo p;
      if (!GetPos((int)GV(SK("t", st)), p) || p.closed) continue;
      if (p.sl == 0) { sum += 1e9; continue; }
      double paid = MathMax(0.0, -p.commission);
      double fut = p.lots * FinancingReservePerLot + MathMax(0.0, p.lots * CommissionPerLotRT - paid);
      sum += ProjectedDownMoney(p.type, ExitQT(p.type), PT(p.sl, gT), GTicks(), p.lots, gV, fut);
   }
   if (GV("req") > 0) sum += GV("req_risk");
   return sum;
}

double OpenLotsTotal()
{
   double s = 0;
   for (int st = 1; st <= 3; st++)
   {
      PosInfo p;
      if (GetPos((int)GV(SK("t", st)), p) && !p.closed) s += p.lots;
   }
   return s;
}

double RiskAllowance(double bseq) { return bseq * SequenceRiskPercent / 100.0; }

// Full money gates for a proposed order. Reason codes feed the Option C classification.
string MoneyGates(int type, double lots, long entryT, long slT, bool isFirst, StageSnap &sn)
{
   if (gV <= 0 || gT <= 0) return "STOP_UNAVAILABLE";
   double rmax = isFirst ? RiskAllowance(Bal()) : GV("allow");
   double propGross = GrossDownMoney(type, entryT, slT, GTicks(), HTicks(), lots, gV);
   string det = "";
   double existing = PlannedRiskExisting(det);
   double planned = existing + propGross + CostReserve(lots);
   gPlanned = planned; gAllow = rmax;
   sn.riskPlanned = planned; sn.riskAllow = rmax;
   if (!RiskGatePasses(planned, rmax)) return "RISK_1PCT";

   // daily headroom (Hday = Eadj - 0.95 x E0), measured from the CURRENT quote
   double cash = CashSince((datetime)GV("sbase"));
   double hday = Headroom(Eq(), cash, GV("e0"), 1.0 - DailyLossCutoffPercent / 100.0);
   double projExisting = ProjectedExisting();
   double projNew = ProjectedDownMoney(type, ExitQT(type), slT, GTicks() + HTicks(), lots, gV, CostReserve(lots));
   sn.headroom = hday; sn.projected = projExisting + projNew;
   if (hday <= 0 || projExisting + projNew > hday + 0.000000001) return "HEADROOM";

   // margin: broker check plus stress scenario with every stop hit at once and an extra gap
   if (!gSim)
   {
      ResetLastError();
      double fm = AccountFreeMarginCheck(Symbol(), type, lots);
      if (fm <= 0 || GetLastError() == 134) return "MARGIN";
   }
   double perLot = MarketInfo(Symbol(), MODE_MARGINREQUIRED);
   if (perLot <= 0) return "MARGIN";
   double used = gSim ? (OpenLotsTotal() * perLot) : AccountMargin();
   double usedAfter = used + lots * perLot;
   double gap = StressGapPrice / gT * (OpenLotsTotal() + lots) * gV;
   double eqStress = Eq() - projExisting - projNew - gap;
   double freeStress = eqStress - usedAfter;
   sn.margin = freeStress;
   if (freeStress <= 0) return "STRESS_MARGIN";
   double lvl = (double)AccountStopoutLevel();
   if (AccountStopoutMode() == 0)
   {
      double ml = (usedAfter > 0) ? eqStress / usedAfter * 100.0 : 1000000.0;
      if (ml <= lvl + MarginSafetyBufferPercent) return "STRESS_MARGIN";
   }
   else if (freeStress <= lvl + MarginSafetyBufferPercent / 100.0 * usedAfter) return "STRESS_MARGIN";
   return "OK";
}


//+------------------------------------------------------------------+
//| Unresolved order requests (Q11)                                   |
//+------------------------------------------------------------------+
datetime gIntentLocal = 0;

void RecordEntry(int stage, int ticket, long intendedT, long intendedSlT, double planned, long swingT, double atr)
{
   PosInfo p;
   if (!GetPos(ticket, p)) return;
   SV(SK("f", stage), (double)PT(p.open, gT));
   SV(SK("l", stage), p.lots);
   SV(SK("isl", stage), (double)intendedSlT);
   SV(SK("csl", stage), p.sl == 0 ? 0.0 : (double)PT(p.sl, gT));
   SV(SK("spr", stage), Ask - Bid);
   SV(SK("slp", stage), Dir(p.type) * (double)(PT(p.open, gT) - intendedT));
   SV(SK("mrg", stage), MarketInfo(Symbol(), MODE_MARGINREQUIRED) * p.lots);
   SV(SK("rsk", stage), planned);
   SV(SK("swg", stage), (double)swingT);
   SV(SK("atr", stage), atr);
}

void ClearIntent(string how)
{
   Print("P3V3: intent cleared (", how, ")");
   LogEvent("INTENT_CLEAR", (int)GV("req"), 0, Bid, 0, how);
   Journal("INTENT_CLEAR " + how);
   SV("req", 0); SV("req_nonce", 0); SV("req_risk", 0); SV("req_t", 0);
   gIntentAlerted = false;
   Persist(true);
}

void StartSequenceState(int type, double bseq, double allow)
{
   SV("act", 1);
   SV("dir", type);
   SV("sid", (double)TimeCurrent());
   SV("bseq", bseq);
   SV("allow", allow);
   SV("closedloss", 0);
   SV("real", 0);
   SV("trl", 0); SV("trR", 0); SV("trH", 0); SV("preq", 0); SV("tmr", 0); SV("exitp", 0);
   for (int k = 1; k <= 3; k++) { SV(SK("t", k), 0); SV(SK("o", k), 0); SV(SK("prot", k), 0); SV(SK("trB", k), 0); }
}

void AdoptOrder(int ticket, int st)
{
   if (!OrderSelect(ticket, SELECT_BY_TICKET)) return;
   int ty = OrderType();
   if (GV("act") <= 0) StartSequenceState(ty, GV("req_bseq"), GV("req_allow"));
   SV(SK("t", st), ticket);
   SV(SK("o", st), 1);
   RecordEntry(st, ticket, (long)GV("req_px"), (long)GV("req_sl"), GV("req_risk"), 0, gAtr);
   Print("P3V3: ADOPTED broker order ", ticket, " as Position ", st, " after an unresolved request.");
   LogEvent("ADOPT", st, ticket, OrderOpenPrice(), OrderStopLoss(), "order found at the broker for an unresolved request");
   Journal("ADOPT ticket " + IntegerToString(ticket) + " stage " + IntegerToString(st));
}

// Searches open orders and history. Elapsed time alone NEVER releases the intent.
void ResolveIntent()
{
   int st = (int)GV("req");
   if (st <= 0) return;
   if (gSim) { ClearIntent("paper request, no broker involved"); return; }
   long nonce = (long)GV("req_nonce");
   int elapsed = (int)MathMax((double)(TimeCurrent() - (datetime)GV("req_t")), (double)(TimeLocal() - gIntentLocal));
   if (gIntentLocal == 0) gIntentLocal = TimeLocal();
   if (TimeLocal() - gLastPoll < PollInterval(elapsed)) return;
   gLastPoll = TimeLocal();

   if (OperatorAttestsNoExecution && OperatorClearIntentNonce == nonce && nonce != 0)
   {
      ClearIntent("operator reconciliation: attested no execution for nonce " + IntegerToString(nonce));
      return;
   }
   int strong = 0, weak = 0, sT = 0, wT = 0;
   int type = (int)GV("req_type");
   double lots = GV("req_lots");
   datetime since = (datetime)GV("req_t") - 120;
   string tag = "P3S" + IntegerToString(st);
   for (int pass = 0; pass < 2; pass++)
   {
      int total = (pass == 0) ? OrdersTotal() : OrdersHistoryTotal();
      for (int i = total - 1; i >= 0 && i >= total - 600; i--)
      {
         if (!OrderSelect(i, SELECT_BY_POS, pass == 0 ? MODE_TRADES : MODE_HISTORY) || !Ours()) continue;
         int tk = OrderTicket();
         if (tk == (int)GV("t1") || tk == (int)GV("t2") || tk == (int)GV("t3")) continue;
         if (OrderType() != type || MathAbs(OrderLots() - lots) > 1e-6 || OrderOpenTime() < since) continue;
         if (StringFind(OrderComment(), "N" + IntegerToString(nonce)) >= 0) { strong++; sT = tk; }
         else if (StringFind(OrderComment(), tag) == 0 || StringLen(OrderComment()) == 0)  { weak++; wT = tk; }
      }
   }
   if (strong == 1 || (strong == 0 && weak == 1))
   {
      AdoptOrder(strong == 1 ? sT : wT, st);
      ClearIntent("matched broker order " + IntegerToString(strong == 1 ? sT : wT));
      return;
   }
   if (strong > 1 || weak > 1)
   {
      SV("ownunc", 1);
      EnterExecutionError("ambiguous broker matches for the unresolved order request (" + IntegerToString(strong) + " strong, " + IntegerToString(weak) + " weak). Suspended; nothing touched.");
      return;
   }
   if (elapsed > 180 && !gIntentAlerted)
   {
      gIntentAlerted = true;
      Notify("Order request for Position " + IntegerToString(st) + " is still UNRESOLVED after 180 s (nonce " + IntegerToString(nonce) +
             "). Entries stay suspended with the risk reserved. Check the broker; reconciliation continues every 5 s.");
   }
}

//+------------------------------------------------------------------+
//| Stage gates and Option C classification (Q4)                      |
//+------------------------------------------------------------------+
// 0 = OK, 1 = TEMPORARY (retry, timeout applies), 2 = PERMANENT for this sequence. Unknown reasons FAIL CLOSED (permanent).
int ReasonClass(string r)
{
   if (r == "OK") return 0;
   string perm = "|LOT_INCOMPATIBLE|RISK_1PCT|HEADROOM|MARGIN|STRESS_MARGIN|STOP_INVALID|STOP_UNAVAILABLE|TREND_DISAGREES|";
   string temp = "|SPREAD|STALE_QUOTE|MARKET_CLOSED|CONTEXT_BUSY|BROKER_STOP_FREEZE|TRANSIENT_REJECT|THROTTLE|TRIGGER_NOT_REACHED|PERSIST_UNAVAILABLE|" +
                 "ERROR_LATCHED|EXIT_PENDING|INTENT_UNRESOLVED|SESSION_HALTED|OWNERSHIP_UNCERTAIN|E0_PENDING|OBSERVING|RESERVES_NOT_CONFIRMED|" +
                 "MARGIN_MODEL_UNCONFIRMED|NO_FRESH_SWING|SPEC_CHANGED|CASHFLOW_UNKNOWN|NY_BLOCK|";
   if (StringFind(perm, "|" + r + "|") >= 0) return 2;
   if (StringFind(temp, "|" + r + "|") >= 0) return 1;
   return 2;
}

// Every gate for one prospective stage, evaluated against fresh facts. Fills the decision snapshot.
string EvaluateStage(int stage, int type, StageSnap &sn)
{
   sn.stage = stage; sn.type = type; sn.reason = "";
   sn.entryT = 0; sn.slT = 0; sn.swingT = 0; sn.atr = gAtr; sn.riskPlanned = 0; sn.riskAllow = 0; sn.headroom = 0; sn.projected = 0; sn.margin = 0;
   RefreshRates();
   sn.bidQ = Bid; sn.askQ = Ask;
   double lots = LotsOfStage(stage);

   if (gPersistCorrupt || !gPersistOk)          return "PERSIST_UNAVAILABLE";
   if (ManualHalt || GV("halt") > 0)            return "SESSION_HALTED";
   if (GV("err") > 0)                           return "ERROR_LATCHED";
   if (GV("exitp") > 0)                         return "EXIT_PENDING";
   if (GV("req") > 0)                           return "INTENT_UNRESOLVED";
   if (GV("ownunc") > 0)                        return "OWNERSHIP_UNCERTAIN";
   if (GV("cashunk") > 0)                       return "CASHFLOW_UNKNOWN";                 // unknown cash-flow class suspends additions (Q13)
   if (GV("e0") <= 0 || (datetime)GV("sday") != BrokerDay()) return "E0_PENDING";
   if (TimeCurrent() < gObserveUntil)           return "OBSERVING";
   if (stage == 1 && BlockNewYork && InHourWindow((int)((TimeCurrent() % 86400) / 3600), NYBlockStartHour, NYBlockEndHour)) return "NY_BLOCK";
   if (!LotOk(lots))                            return "LOT_INCOMPATIBLE";
   string qr = QuoteReason();
   if (qr != "OK")                              return qr;
   if (!gSim && !IsTesting() && (IsTradeContextBusy() || !IsTradeAllowed())) return "CONTEXT_BUSY";
   if (PT(Ask, gT) - PT(Bid, gT) > PT(MaxSpreadDollars, gT)) return "SPREAD";            // 0.60 inclusive, 0.61 rejected
   if (!gSim && !IsTesting())
   {
      if (!ReservesConfirmed)                   return "RESERVES_NOT_CONFIRMED";
      if (!MarginModelConfirmed)                return "MARGIN_MODEL_UNCONFIRMED";
   }
   if (!TrendEligible(type))                    return "TREND_DISAGREES";
   if (stage == 1 && !FreshAfterFinish())       return "NO_FRESH_SWING";

   int si = LastSwingIdx(gS15, (type == OP_BUY) ? -1 : 1);                                // latest accepted OPPOSING swing at this decision
   if (si < 0)                                  return "STOP_UNAVAILABLE";
   long entryT = EntryQT(type);
   long slT = 0;
   string w = "";
   sn.entryT = entryT; sn.swingT = gS15.pT[si];
   if (!StructuralStopT(type, entryT, gS15.pT[si], gAtr, gT, StopBufferATRMult, MaxStopATRMult, slT, w)) return "STOP_INVALID";
   sn.slT = slT;
   double advDist = Dir(type) * ((double)entryT + Dir(type) * HTicks() - (double)slT);       // 2 x ATR cap also against the reserved adverse fill
   if (advDist > MaxStopATRMult * gAtr / gT + TOL) return "STOP_INVALID";
   if (Dir(type) * (double)(ExitQT(type) - slT) < (double)CeilT(MinStopDist() / gT)) return "BROKER_STOP_FREEZE";
   return MoneyGates(type, lots, entryT, slT, stage == 1, sn);
}

void LogDecision(StageSnap &sn, string verdict)
{
   LogEvent("DECISION", sn.stage, 0, TPx(sn.entryT, gT), TPx(sn.slT, gT),
            verdict + " " + (sn.type == OP_BUY ? "BUY" : "SELL") + "; swing " + DoubleToString(TPx(sn.swingT, gT), 2) + "; atr " + DoubleToString(sn.atr, 2) +
            "; bid " + DoubleToString(sn.bidQ, 2) + " ask " + DoubleToString(sn.askQ, 2) + "; risk " + DoubleToString(sn.riskPlanned, 2) + "/" + DoubleToString(sn.riskAllow, 2) +
            "; headroom " + DoubleToString(sn.headroom, 2) + " projected " + DoubleToString(sn.projected, 2) + "; stress free margin " + DoubleToString(sn.margin, 2) +
            "; trend M15 " + DirText(gS15.dir) + " H1 " + DirText(gS1H.dir) + "; gate " + sn.reason);
}

//+------------------------------------------------------------------+
//| Stop moves: never loosen, verify the ACTUAL stop                  |
//+------------------------------------------------------------------+
bool MoveStopT(int t, long newT)
{
   PosInfo p;
   if (!GetPos(t, p) || p.closed) return false;
   int ty = p.type;
   long cur = (p.sl == 0) ? 0 : PT(p.sl, gT);
   if (cur != 0 && !MoreProtT(ty, cur, newT)) return Dir(ty) * (double)(cur - newT) >= 0;      // already at or beyond
   string qr = QuoteReason();
   if (qr != "OK") { Reject("Stop on ticket " + IntegerToString(t) + " waits: " + qr + ". Existing protection kept."); return false; }
   long q = ExitQT(ty);
   if (Dir(ty) * (double)(q - newT) < (double)CeilT(MinStopDist() / gT))
   {
      Reject("Stop on ticket " + IntegerToString(t) + " waits: the target is closer to price than the broker allows. Existing protection kept.");
      return false;
   }
   long fz = CeilT(MarketInfo(Symbol(), MODE_FREEZELEVEL) * Point / gT);
   if (cur != 0 && fz > 0 && MathAbs(q - cur) <= fz)
   {
      Reject("Stop on ticket " + IntegerToString(t) + " waits: price is inside the broker's freeze level.");
      return false;
   }
   int err = 0;
   bool sent = BrokerModify(t, newT, err);
   PosInfo v;
   bool verified = sent && GetPos(t, v) && !v.closed && v.sl != 0 && Dir(ty) * (double)(PT(v.sl, gT) - newT) >= 0;
   int st = StageOfTicket(t);
   LogEvent("STOP_MOVE", st, t, TPx(q, gT), TPx(newT, gT), (verified ? "confirmed" : "NOT confirmed") + ", old stop " + DoubleToString(p.sl, Digits) + (sent ? "" : ", error " + IntegerToString(err)));
   if (!sent)
   {
      if (!UncertainError(err)) PendingClear();           // a definitive refusal: nothing is in doubt
      gModFails++;
      Reject("Stop modification failed on ticket " + IntegerToString(t) + " (error " + IntegerToString(err) + "). Not counted as done.");
      return false;
   }
   if (!verified)
   {
      EnterExecutionError("the broker accepted a stop modification on ticket " + IntegerToString(t) + " but the actual stop does not match the target");
      return false;
   }
   PendingClear();
   gModFails = 0;
   if (st > 0) SV(SK("csl", st), (double)PT(v.sl, gT));
   return true;
}

//+------------------------------------------------------------------+
//| Ticket bookkeeping, trade log                                     |
//+------------------------------------------------------------------+
string CloseCodeText(int c)
{
   if (c == EXIT_EARLY) return "bot close: early closure of a required stage (Q5)";
   if (c == EXIT_CEIL)  return "bot close: session profit ceiling";
   if (c == EXIT_CUT)   return "bot close: session loss cutoff";
   if (c == EXIT_RISK)  return "bot close: planned risk exceeded";
   if (c == EXIT_ERR)   return "bot close: error procedure";
   if (c == EXIT_FILL)  return "bot close: fill violated risk or distance";
   if (c == 8)          return "bot close: trailing target already crossed";
   return "other (manual or broker action)";
}

string ExitReason(PosInfo &p)
{
   if (p.sl != 0 && MathAbs(p.closePx - p.sl) <= 0.50 + SimStopSlippage)
      return (Dir(p.type) * (p.sl - p.open) > 0) ? "profit stop" : "emergency stop";
   int cx = (int)GV("cx");
   if (cx > 0) return CloseCodeText(cx);
   return "other (manual or broker action)";
}

void LogTrade(PosInfo &p, int stage)
{
   if (!WriteCsvLogs) return;
   string fn = "P3V3_" + IntegerToString(AccountNumber()) + "_trades.csv";
   int h = FileOpen(fn, FILE_READ | FILE_WRITE | FILE_CSV | FILE_SHARE_READ | FILE_SHARE_WRITE, ',');
   if (h == INVALID_HANDLE) return;
   if (FileSize(h) == 0)
      FileWrite(h, "close_time", "mode", "sid", "stage", "dir", "ticket", "open_time", "entry", "lots", "initial_sl", "last_sl", "exit_price", "exit_reason",
                "gross", "commission", "swap", "net", "spread_entry", "slippage", "margin", "risk_at_entry", "swing", "atr", "session", "entry_reason",
                "close_time_utc", "gmt_offset_s");
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, TStr(p.closeT), ModeText(), (long)GV("sid"), stage, (p.type == OP_BUY ? "BUY" : "SELL"), p.ticket, TStr(p.openT),
             DoubleToString(p.open, Digits), DoubleToString(p.lots, 2), DoubleToString(TPx((long)GV(SK("isl", stage)), gT), Digits), DoubleToString(p.sl, Digits),
             DoubleToString(p.closePx, Digits), ExitReason(p), DoubleToString(p.gross, 2), DoubleToString(p.commission, 2), DoubleToString(p.swap, 2), DoubleToString(p.pnl, 2),
             DoubleToString(GV(SK("spr", stage)), 2), DoubleToString(GV(SK("slp", stage)) * gT, 2), DoubleToString(GV(SK("mrg", stage)), 2),
             DoubleToString(GV(SK("rsk", stage)), 2), DoubleToString(TPx((long)GV(SK("swg", stage)), gT), Digits), DoubleToString(GV(SK("atr", stage)), 2),
             TimeToString((datetime)GV("sday"), TIME_DATE), "structure M15+H1 agree, gates passed",
             TStr(p.closeT - (TimeCurrent() - TimeGMT())), (int)(TimeCurrent() - TimeGMT()));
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
      if (found && !p.closed) continue;
      if (!found)
      {
         EnterExecutionError("ticket " + IntegerToString(t) + " is in neither the open orders nor the history. Set Account History to All History. History absence is NOT proof the order is gone.");
         continue;
      }
      Print("P3V3: Position ", st, " closed at ", DoubleToString(p.closePx, Digits), ", net P/L ", DoubleToString(p.pnl, 2), ", ", ExitReason(p), ".");
      LogEvent("EXIT", st, t, p.closePx, p.sl, ExitReason(p) + ", net " + DoubleToString(p.pnl, 2));
      LogTrade(p, st);
      SV("real", GV("real") + p.pnl);
      SV("closedloss", GV("closedloss") + MathMax(0.0, -p.pnl));       // winners never offset losers
      SV(SK("t", st), 0);
      SV(SK("h", st), t);
      SV(SK("prot", st), 0);
      if (MathAbs(p.lots - GV(SK("l", st))) > 1e-6 && GV(SK("l", st)) > 0)
      {
         EnterExecutionError("ticket " + IntegerToString(t) + " closed with " + DoubleToString(p.lots, 2) + " lots against " + DoubleToString(GV(SK("l", st)), 2) + ": a partial close left a remainder under another ticket");
         LatchExit(EXIT_ERR, "partial close");
      }
      // Q5 / H2: a required stage disappearing before the durable trailing latch ends the sequence
      if (GV("trl") <= 0 && GV("exitp") <= 0)
         LatchExit(EXIT_EARLY, "Position " + IntegerToString(st) + " closed before trailing was latched");
   }
}

void FinishIfDone()
{
   if (GV("act") <= 0) return;
   if (GV("t1") > 0 || GV("t2") > 0 || GV("t3") > 0) return;
   if (GV("req") > 0 || CountOwnedOpen() > 0) return;
   Print("P3V3: sequence FINISHED. Realized net ", DoubleToString(GV("real"), 2), ". A new sequence needs a fresh accepted swing and both trends.");
   LogEvent("SEQ_END", 0, 0, Bid, 0, "realized net " + DoubleToString(GV("real"), 2) + ", closed losses " + DoubleToString(GV("closedloss"), 2));
   Journal("SEQ_END net " + DoubleToString(GV("real"), 2));
   for (int k = 1; k <= 3; k++)
   {
      if (gSim && GV(SK("h", k)) > 0) PaperPurge((int)GV(SK("h", k)));
      string keys[] = {"t", "o", "h", "f", "l", "isl", "csl", "prot", "trB", "spr", "slp", "mrg", "rsk", "swg", "atr", "fix"};
      for (int i = 0; i < ArraySize(keys); i++) KDel(SK(keys[i], k));
   }
   string seqkeys[] = {"act", "dir", "bseq", "allow", "closedloss", "real", "trl", "trR", "trH", "preq", "tmr", "exitp", "exitt", "cx"};
   for (int j = 0; j < ArraySize(seqkeys); j++) KDel(seqkeys[j]);
   SV("finT", (double)TimeCurrent());
   gProtBlockSince = 0; gProtBlockAlerted = false;
   Persist(true);
}

//+------------------------------------------------------------------+
//| Exit procedure and error procedure (Q5, Q12, Q13)                 |
//+------------------------------------------------------------------+
datetime gLastExitTry = 0;

bool CloseAllOwned(string why, int code)
{
   SV("cx", code);
   if (!IsTesting() && !IsConnected()) { gStatus = "Exit pending: disconnected. Existing broker stops stay in place; retrying."; return false; }
   RefreshRates();
   Print("P3V3: closing all owned positions: ", why);
   LogEvent("CLOSE_ALL", 0, 0, Bid, 0, why);
   bool allOk = true;
   if (gSim)
   {
      for (int st = 1; st <= 3; st++)
      {
         int t = (int)GV(SK("t", st));
         if (t > 0) { PosInfo p; if (GetPos(t, p) && !p.closed) BrokerClose(t); }
      }
      return true;
   }
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int ty = OrderType();
      int tk = OrderTicket();
      if (ty == OP_BUY || ty == OP_SELL) { if (!BrokerClose(tk)) allOk = false; }
      else if (!OrderDelete(tk)) { Print("P3V3: could not cancel pending order ", tk, ". Error ", GetLastError()); allOk = false; }
   }
   return allOk;
}

void ExitProcedure()
{
   if (GV("exitp") <= 0) return;
   if (gLastExitTry > 0 && TimeLocal() - gLastExitTry < 5) return;          // bounded retry interval, no blocking loops
   gLastExitTry = TimeLocal();
   gStatus = "EXIT in progress: " + CloseCodeText((int)GV("exitp"));
   ResolveIntent();                                                          // a late fill must be found, then closed
   CloseAllOwned(CloseCodeText((int)GV("exitp")), (int)GV("exitp"));
   SyncTickets();
   if (CountOwnedOpen() == 0 && GV("req") <= 0)
   {
      if (GV("act") > 0) FinishIfDone();
      else { SV("exitp", 0); SV("exitt", 0); Persist(true); }
   }
}

bool OwnedTicket(int t)
{
   if (gSim) return true;
   if (!OrderSelect(t, SELECT_BY_TICKET)) return false;
   return Ours();
}

// Q12: a verified owned order with a missing or LESS protective stop than the last confirmed one.
void CheckProtectionIntegrity()
{
   for (int st = 1; st <= 3; st++)
   {
      int t = (int)GV(SK("t", st));
      PosInfo p;
      if (t <= 0 || !GetPos(t, p) || p.closed) continue;
      long csl = (long)GV(SK("csl", st));
      long cur = (p.sl == 0) ? 0 : PT(p.sl, gT);
      bool bad = (p.sl == 0) || (csl != 0 && MoreProtT(p.type, cur, csl));
      if (!bad) continue;
      EnterExecutionError("ticket " + IntegerToString(t) + " (Position " + IntegerToString(st) + ") " + (p.sl == 0 ? "has no stop" : "has a stop LESS protective than the last confirmed one"));
      if (!OwnedTicket(t)) { SV("ownunc", 1); Notify("Ticket " + IntegerToString(t) + " ownership cannot be verified. Nothing was touched."); continue; }
      if (TimeLocal() - gLastErrProc < 5) continue;
      gLastErrProc = TimeLocal();
      if (!IsTesting() && !IsConnected()) { Notify("Missing protection on ticket " + IntegerToString(t) + " while disconnected. Retrying every 5 s when connected."); continue; }
      long want = (csl != 0) ? csl : (long)GV(SK("isl", st));
      bool fixedIt = false;
      if (GV(SK("fix", st)) <= 0)
      {
         SV(SK("fix", st), 1);                                               // exactly ONE restore attempt
         if (want != 0 && MoveStopT(t, want)) fixedIt = true;
      }
      if (fixedIt) LogEvent("ERR_FIX", st, t, Bid, TPx(want, gT), "recorded stop restored and verified; error stays latched until acknowledged");
      else
      {
         PosInfo chk;
         if (GetPos(t, chk) && !chk.closed)
         {
            LogEvent("ERR_CLOSE", st, t, Bid, 0, "stop could not be restored and verified; closing at market (Q5 applies)");
            SV("cx", EXIT_ERR);
            BrokerClose(t);
            LatchExit(EXIT_ERR, "missing protection could not be restored on ticket " + IntegerToString(t));
         }
      }
   }
}

// Owned orders unknown to the saved state: never touched, always alerted (Q12). Called every 5 s on real accounts.
void ReconcileOwnership()
{
   if (gSim) return;
   gLastRecon = TimeLocal();
   for (int i = OrdersTotal() - 1; i >= 0; i--)
   {
      if (!OrderSelect(i, SELECT_BY_POS, MODE_TRADES) || !Ours()) continue;
      int tk = OrderTicket();
      if (tk == (int)GV("t1") || tk == (int)GV("t2") || tk == (int)GV("t3")) continue;
      if (GV("req") > 0 || GV("exitp") > 0) continue;                        // intent resolution or the exit will deal with it
      SV("ownunc", 1);
      EnterExecutionError("owned order " + IntegerToString(tk) + " is not in the saved state. Not touched.");
   }
}

// A pending write-ahead record is only ever reconciled by RE-READING broker facts, never by a blind second mutation.
void ReconcilePending()
{
   int t = (int)GV("pa_t");
   if (t <= 0 || gSim) return;
   PosInfo p;
   if (!GetPos(t, p)) { EnterExecutionError("pending action on ticket " + IntegerToString(t) + ": the ticket cannot be found. Not retried blindly."); return; }
   if (p.closed) { PendingClear(); return; }
   int kind = (int)GV("pa_k");
   if (kind == 1 && p.sl != 0 && Dir(p.type) * (double)(PT(p.sl, gT) - (long)GV("pa_tg")) >= 0) { PendingClear(); return; }
   if (TimeCurrent() - (datetime)GV("pa_ts") > 30)
   {
      Print("P3V3: pending ", PendingKindText(kind), " on ticket ", t, " is read back as NOT applied; normal logic will decide again.");
      PendingClear();
   }
}

//+------------------------------------------------------------------+
//| Entry (Q9, Q11, H2)                                               |
//+------------------------------------------------------------------+
bool OpenStage(int stage, int type)
{
   string nm = "Position " + IntegerToString(stage);
   StageSnap sn;
   string r = EvaluateStage(stage, type, sn);          // refreshed immediately before the send
   sn.reason = r;
   if (r != "OK") { LogDecision(sn, "ABORT"); Reject(nm + " not sent: " + r); return false; }

   double lots = LotsOfStage(stage);
   double bseq = (stage == 1) ? Bal() : GV("bseq");
   double allow = (stage == 1) ? RiskAllowance(bseq) : GV("allow");
   double reserved = GrossDownMoney(type, sn.entryT, sn.slT, GTicks(), HTicks(), lots, gV) + CostReserve(lots);
   long nonce = (long)(TimeCurrent() % 1000000000);
   double px = (type == OP_BUY) ? Ask : Bid;
   double slPx = NormalizeDouble(TPx(sn.slT, gT), Digits);

   // Durable intent BEFORE the send.
   SV("req", stage); SV("req_nonce", (double)nonce); SV("req_type", type); SV("req_lots", lots); SV("req_px", (double)sn.entryT); SV("req_sl", (double)sn.slT);
   SV("req_risk", reserved); SV("req_t", (double)TimeCurrent()); SV("req_bseq", bseq); SV("req_allow", allow);
   LogDecision(sn, "SEND");
   Journal("INTENT stage " + IntegerToString(stage) + " nonce " + IntegerToString(nonce) + " type " + IntegerToString(type) + " lots " + DoubleToString(lots, 2) + " sl " + DoubleToString(slPx, Digits));
   if (!Persist(true))
   {
      SV("req", 0); SV("req_nonce", 0); SV("req_risk", 0);
      Reject(nm + " not sent: the durable intent could not be written and verified.");
      return false;
   }
   gIntentLocal = TimeLocal();
   gLastPoll = 0;
   int err = 0;
   int ticket = BrokerOpen(type, lots, px, slPx, stage, nonce, err);
   if (ticket < 0)
   {
      if (UncertainError(err))
      {
         Reject(nm + ": no confirmation from the broker (error " + IntegerToString(err) + "). The request stays UNRESOLVED; no new entries until it is reconciled.");
         return false;
      }
      ClearIntent("definitive broker rejection, error " + IntegerToString(err));
      Reject(nm + " rejected by the broker (error " + IntegerToString(err) + "). No order without a stop is ever sent.");
      return false;
   }

   if (stage == 1 && GV("act") <= 0) StartSequenceState(type, bseq, allow);
   SV(SK("t", stage), ticket);
   SV(SK("o", stage), 1);
   SV("tmr", 0);
   RecordEntry(stage, ticket, sn.entryT, sn.slT, reserved, sn.swingT, sn.atr);
   ClearIntent("fill confirmed, ticket " + IntegerToString(ticket));

   PosInfo p;
   if (!GetPos(ticket, p) || p.closed)
   {
      EnterExecutionError(nm + " was sent but cannot be read back from the broker");
      LatchExit(EXIT_FILL, "unreadable fill");
      return false;
   }
   long fillT = PT(p.open, gT);
   LogEvent("ENTRY", stage, ticket, p.open, p.sl, (type == OP_BUY ? "BUY " : "SELL ") + DoubleToString(p.lots, 2) + " lots, fill " + DoubleToString(p.open, Digits) +
            ", intended " + DoubleToString(TPx(sn.entryT, gT), Digits) + ", planned risk " + DoubleToString(sn.riskPlanned, 2) + " of " + DoubleToString(allow, 2));
   Print("P3V3: opened ", nm, " ", (type == OP_BUY ? "BUY " : "SELL "), DoubleToString(p.lots, 2), " at ", DoubleToString(p.open, Digits), ", emergency stop ", DoubleToString(p.sl, Digits),
         (gSim ? " [PAPER]" : ""));
   if (MathAbs(p.lots - lots) > 1e-6)
   {
      EnterExecutionError(nm + " filled with " + DoubleToString(p.lots, 2) + " lots instead of " + DoubleToString(lots, 2) + ". No top-up: the sequence exits.");
      LatchExit(EXIT_FILL, "partial or unexpected fill");
      return true;
   }
   if (p.sl == 0 || MathAbs(PT(p.sl, gT) - sn.slT) > 1)
   {
      EnterExecutionError(nm + " is open without the required emergency stop");
      CheckProtectionIntegrity();
      return true;
   }
   if (Dir(type) * (double)(fillT - sn.slT) > MaxStopATRMult * sn.atr / gT + TOL)
   {
      EnterExecutionError(nm + " filled so far from its stop that it breaks the 2 x ATR cap (slippage). The offending stage is closed and the sequence exits.");
      LatchExit(EXIT_FILL, "actual fill breaks the distance cap");
      return true;
   }
   string det = "";
   double pl = PlannedRiskExisting(det);
   if (!RiskGatePasses(pl, allow))
   {
      EnterExecutionError(nm + " actual fill pushes the planned risk to " + DoubleToString(pl, 2) + " over " + DoubleToString(allow, 2));
      LatchExit(EXIT_RISK, "planned risk exceeded after the actual fill");
      return true;
   }
   gStatus = "Opened " + nm + ".";
   return true;
}

//+------------------------------------------------------------------+
//| Protection (Q6), Option C (Q4), trailing                          |
//+------------------------------------------------------------------+
int NewestOpened()
{
   int k = 0;
   for (int s = 1; s <= 3; s++) if (GV(SK("o", s)) > 0) k = s;
   return k;
}

bool AllProtectedAligned()
{
   long req = (long)GV("preq");
   int open = 0;
   for (int s = 1; s <= 3; s++)
   {
      int t = (int)GV(SK("t", s));
      if (t <= 0) continue;
      PosInfo p;
      if (!GetPos(t, p) || p.closed) return false;            // H2: every ticket is RESELECTED, not remembered
      open++;
      if (GV(SK("prot", s)) <= 0 || req == 0 || p.sl == 0) return false;
      int ty = p.type;
      if (Dir(ty) * (double)(PT(p.sl, gT) - req) < 0) return false;
   }
   return open > 0;
}

void ProtectStep(int type)
{
   int k = 0;
   for (int s = 3; s >= 1; s--) if ((int)GV(SK("t", s)) > 0) { k = s; break; }
   if (k == 0 || GV(SK("prot", k)) > 0) return;
   int tk = (int)GV(SK("t", k));
   long fillT = FillTOf(tk);
   if (fillT == 0) return;
   if (Dir(type) * (double)(ExitQT(type) - fillT) < TriggerDollars / gT - TOL) return;          // trigger is measured from the ACTUAL fill
   if (QuoteReason() != "OK") return;
   long target = ProtectTargetT(type, fillT, ProtectDollars / gT);
   bool all = true;
   for (int j = k; j >= 1; j--)
   {
      int tj = (int)GV(SK("t", j));
      if (tj <= 0) continue;
      long cur = StopTOf(tj);
      if (cur != 0 && Dir(type) * (double)(cur - target) >= 0) continue;                          // already as good or better
      if (!MoveStopT(tj, target)) all = false;
   }
   if (all)
   {
      for (int j2 = 1; j2 <= k; j2++) if ((int)GV(SK("t", j2)) > 0) SV(SK("prot", j2), 1);
      SV("preq", (double)target);
      SV("tmr", (double)TimeCurrent());               // the 15-minute abandonment timer starts when protection is fully verified
      gProtBlockSince = 0; gProtBlockAlerted = false;
      LogEvent("PROTECTED", k, tk, TPx(ExitQT(type), gT), TPx(target, gT), "Position " + IntegerToString(k) + " protected, all survivors aligned");
      Persist(true);
   }
   else
   {
      if (gProtBlockSince == 0) gProtBlockSince = TimeCurrent();
      if (!gProtBlockAlerted && TimeCurrent() - gProtBlockSince >= ProtectionAlertMinutes * 60)
      {
         gProtBlockAlerted = true;
         Notify("Protection for Position " + IntegerToString(k) + " has been blocked for " + IntegerToString(ProtectionAlertMinutes) + " minutes. The structural stops remain; nothing was loosened.");
      }
   }
}

void EnterTrailing(string why)
{
   if (GV("req") > 0) return;                         // never abandon an unresolved request this way
   if (!AllProtectedAligned()) return;
   int type = (int)GV("dir");
   SV("trl", 1);
   SV("trR", (double)ExitQT(type));
   SV("trH", 0);
   for (int s = 1; s <= 3; s++) if ((int)GV(SK("t", s)) > 0) SV(SK("trB", s), (double)StopTOf((int)GV(SK("t", s))));
   Persist(true);
   Print("P3V3: TRAILING_ONLY (", why, "). Reference ", DoubleToString(TPx(ExitQT(type), gT), Digits), ". No return to staging.");
   LogEvent("TRAIL_START", 0, 0, TPx(ExitQT(type), gT), 0, why);
   Journal("TRAILING_LATCH " + why);
}

void TrailStep(int type)
{
   if (QuoteReason() != "OK") return;
   long q = ExitQT(type);
   double mv = Dir(type) * (double)(q - (long)GV("trR"));
   if (mv > GV("trH")) { SV("trH", mv); Persist(true); }             // high-water mark is durable BEFORE any modification
   long n = TrailStepsN(GV("trH"), TrailTriggerDollars / gT);
   if (n <= 0) return;
   for (int s = 1; s <= 3; s++)
   {
      int t = (int)GV(SK("t", s));
      PosInfo p;
      if (t <= 0 || !GetPos(t, p) || p.closed) continue;
      long cur = (p.sl == 0) ? 0 : PT(p.sl, gT);
      long tgt = TrailTargetT(type, (long)GV(SK("trB", s)), TrailStepDollars / gT, n);
      if (cur != 0 && !MoreProtT(type, cur, tgt)) continue;           // never less protective than the confirmed stop
      bool crossed = (type == OP_BUY) ? (tgt >= q) : (tgt <= q);
      if (crossed)
      {
         LogEvent("TRAIL_CROSSED", s, t, TPx(q, gT), TPx(tgt, gT), "desired stop already behind a fresh executable quote; closing at market");
         SV("cx", 8);
         BrokerClose(t);
         continue;
      }
      MoveStopT(t, tgt);
   }
}

void StageControl(int type)
{
   if (GV("trl") > 0) return;
   int newest = NewestOpened();
   if (newest == 0 || (int)GV(SK("t", newest)) <= 0) return;
   if (!AllProtectedAligned()) return;
   int nxt = newest + 1;
   if (nxt > 3) { EnterTrailing("all three positions protected and aligned"); return; }
   datetime tmr = (datetime)GV("tmr");
   if (tmr > 0 && TimeCurrent() - tmr >= TempBlockAbandonMinutes * 60) { EnterTrailing("no addition within " + IntegerToString(TempBlockAbandonMinutes) + " minutes of protection"); return; }
   if (TimeLocal() - gLastEval < StageRetrySeconds) return;
   gLastEval = TimeLocal();
   StageSnap sn;
   string r = EvaluateStage(nxt, type, sn);
   int cls = ReasonClass(r);
   if (cls == 2) { sn.reason = r; LogDecision(sn, "PERMANENT"); EnterTrailing("permanent rejection of Position " + IntegerToString(nxt) + ": " + r); return; }
   long fT = FillTOf((int)GV(SK("t", newest)));
   if (Dir(type) * (double)(ExitQT(type) - fT) < TriggerDollars / gT - TOL) { gStatus = "Position " + IntegerToString(nxt) + " waits: the trigger must be regained."; return; }
   if (cls == 1) { sn.reason = r; Reject("Position " + IntegerToString(nxt) + " temporarily blocked: " + r); return; }
   OpenStage(nxt, type);
}

void ManageSequence()
{
   if (GV("act") <= 0 || gPersistCorrupt) return;
   int type = (int)GV("dir");
   CheckProtectionIntegrity();
   if (GV("exitp") > 0) { ExitProcedure(); return; }
   if (GV("ownunc") > 0) { gStatus = "Ownership uncertain: stops preserved, nothing modified. Reconcile manually."; return; }
   string det = "";
   double pl = PlannedRiskExisting(det);
   gPlanned = pl; gAllow = GV("allow");
   if (!RiskGatePasses(pl, GV("allow"))) { LatchExit(EXIT_RISK, "planned risk " + DoubleToString(pl, 2) + " exceeds " + DoubleToString(GV("allow"), 2) + " (" + det + ")"); ExitProcedure(); return; }
   if (GV("trl") > 0) { TrailStep(type); return; }
   ProtectStep(type);
   StageControl(type);
}

//+------------------------------------------------------------------+
//| State machine (spec D)                                            |
//+------------------------------------------------------------------+
int DeriveState()
{
   if (GV("err") > 0) return ST_EXECUTION_ERROR;
   if (GV("act") > 0)
   {
      if (GV("trl") > 0) return ST_TRAILING_ONLY;
      int k = NewestOpened();
      bool prot = (k > 0 && GV(SK("prot", k)) > 0);
      if (prot && k < 3 && AllProtectedAligned()) return (k == 1) ? ST_P2_ELIGIBILITY : ST_P3_ELIGIBILITY;
      if (k == 3) return prot ? ST_P3_PROTECTED : ST_P3_ACTIVE;
      if (k == 2) return prot ? ST_P2_PROTECTED : ST_P2_ACTIVE;
      return prot ? ST_P1_PROTECTED : ST_P1_ACTIVE;
   }
   if (ManualHalt || GV("halt") > 0) return ST_SESSION_HALTED;
   if (GV("finT") > 0 && !FreshAfterFinish()) return ST_SEQUENCE_FINISHED;
   if (TimeCurrent() < gObserveUntil) return ST_OBSERVE;
   if (!(gS15.ok && gS1H.ok) || gS15.dir == 0 || gS1H.dir != gS15.dir) return ST_WAIT_FOR_TREND;
   return ST_P1_ELIGIBILITY;
}

void NoteState(int s)
{
   if (s == gState) return;
   Print("P3V3: state ", StateName(gState), " -> ", StateName(s));
   LogEvent("STATE", 0, 0, Bid, 0, StateName(gState) + " -> " + StateName(s));
   gState = s;
   SV("state", s);
}

void TryStartSequence()
{
   datetime bar = iTime(Symbol(), StructTF, 0);
   if ((datetime)GV("lastbar") == bar) return;          // one Position 1 attempt per completed primary bar, persisted
   SV("lastbar", (double)bar);
   int type = (gS15.dir > 0) ? OP_BUY : OP_SELL;
   if (CountOwnedOpen() > 0) { Reject("Position 1 not sent: owned orders exist but no sequence is saved. Reconcile first."); return; }
   OpenStage(1, type);
}

void Run()
{
   NoteTick();
   if (!gLockHeld) return;
   if (gPersistCorrupt) { gStatus = "STATE FILES CORRUPT: entries prohibited, broker stops retained."; return; }
   if (!gSim && !IsTesting() && !IsTradeAllowed()) { gStatus = "Trading is OFF. Turn on AutoTrading."; return; }
   if (MathAbs(SpecSignature() - GV("specsig")) > 0.000001)
   {
      string w = "";
      bool okSpec = LoadSpec(w);
      LogEvent("SPEC_CHANGED", 0, 0, Bid, 0, "broker contract data changed: " + (okSpec ? "reloaded" : w));
      if (!okSpec) { gStatus = "Broker spec invalid: " + w; return; }
      if (GV("specsig") != 0 && GV("act") > 0) EnterExecutionError("broker contract data changed during an open sequence");
      SV("specsig", SpecSignature());
   }
   RefreshStructure();
   ReconcilePending();
   if (gSim) PaperTick();
   UpdateSession();
   SyncTickets();
   ResolveIntent();
   if (!gSim && TimeLocal() - gLastRecon >= 5) ReconcileOwnership();
   FinishIfDone();

   int st = DeriveState();
   NoteState(st);
   if (GV("exitp") > 0) ExitProcedure();
   else if (GV("act") > 0) { ManageSequence(); FinishIfDone(); }
   else
   {
      switch (st)
      {
         case ST_SESSION_HALTED:    gStatus = "Session halted. Trading resumes next broker day."; break;
         case ST_SEQUENCE_FINISHED: gStatus = "Sequence finished. A new accepted swing and both trends are needed."; break;
         case ST_OBSERVE:           gStatus = "Observing until " + TimeToString(gObserveUntil, TIME_MINUTES) + " before Position 1."; break;
         case ST_WAIT_FOR_TREND:    gStatus = "WAIT: M15 " + DirText(gS15.dir) + ", H1 " + DirText(gS1H.dir) + ". Both must agree."; break;
         case ST_P1_ELIGIBILITY:    TryStartSequence(); break;
      }
   }
   Persist();
}

//+------------------------------------------------------------------+
//| Life cycle and panel                                              |
//+------------------------------------------------------------------+
void ShowStatus();

int OnInit()
{
   gSim = SimulationMode;
   if (!IsDemo() && !IsTesting()) { Alert("XAUUSD_P_Structure_v3 is DEMO-ONLY. It will not run on a live account."); return INIT_FAILED; }
   if (NewsdayEnabled) { Alert("Newsday execution is disabled. Set NewsdayEnabled = false."); return INIT_PARAMETERS_INCORRECT; }
   string sym = Symbol();
   if (AllowedSymbol != "")
   {
      if (sym != AllowedSymbol) { Alert("Chart symbol ", sym, " is not the configured AllowedSymbol ", AllowedSymbol); return INIT_FAILED; }
   }
   else
   {
      StringToUpper(sym);
      if (StringFind(sym, "XAU") < 0 && StringFind(sym, "GOLD") < 0) { Alert("This EA only runs on a gold chart. This chart is ", Symbol()); return INIT_FAILED; }
   }
   if (ATRPeriod < 1 || LookbackBars < 60 || LookbackBars > 400 || DisplacementATRMult < 0 || StopBufferATRMult < 0 || MaxStopATRMult <= 0 ||
       Lots1 <= 0 || Lots2 <= 0 || Lots3 <= 0 || SequenceRiskPercent <= 0 || TriggerDollars <= ProtectDollars || ProtectDollars <= 0 ||
       TrailTriggerDollars <= 0 || TrailStepDollars <= 0 || ProfitMilestonePercent >= ProfitCeilingPercent || DailyLossCutoffPercent <= 0 ||
       ObservationMinutes < 0 || TrendStepATRMult < 0 || QuoteMaxAgeSeconds < 1 || StageRetrySeconds < 1 || TempBlockAbandonMinutes < 1 ||
       NYBlockStartHour < 0 || NYBlockStartHour > 23 || NYBlockEndHour < 0 || NYBlockEndHour > 23 || ExitSlippageReserve < 0 || EntrySlippageReserve < 0 || CommissionPerLotRT < 0 || FinancingReservePerLot < 0 || StressGapPrice < 0 || MarginSafetyBufferPercent < 0)
   {
      Print("P3V3: invalid inputs. Check lookback (60-400), Trigger > Protect > 0, milestone < ceiling and non-negative reserves.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if (RunSelfTests && !SelfTestsPass()) { Alert("XAUUSD_P_Structure_v3: the rule self-tests FAILED. The EA will not start. See the Experts log."); return INIT_FAILED; }

   string why = "";
   if (!LoadSpec(why)) { Alert("XAUUSD_P_Structure_v3: ", why); return INIT_FAILED; }

   gNS = "P3V3_" + ModeText() + "_" + IntegerToString(AccountNumber()) + "_" + IntegerToString(MagicNumber);
   string modes[3] = {"SIM", "DEMO", "TEST"};
   for (int m = 0; m < 3; m++)
   {
      if (modes[m] == ModeText()) continue;
      string other = "P3V3_" + modes[m] + "_" + IntegerToString(AccountNumber()) + "_" + IntegerToString(MagicNumber);
      if (PeekKey(other, "act") > 0 || PeekKey(other, "req") > 0)
      {
         Alert("XAUUSD_P_Structure_v3: the ", modes[m], " mode still has an open sequence or unresolved request. Mode changes need flatness in the previous mode.");
         return INIT_FAILED;
      }
   }
   if (IsTesting()) { FileDelete(gNS + "_A.sav"); FileDelete(gNS + "_B.sav"); FileDelete(gNS + "_journal.log"); }
   if (!AcquireLock()) return INIT_FAILED;

   KLoad();
   if (gSim && !KHas("pbal")) { SV("pbal", AccountBalance()); }
   if (!gSim && !gPersistCorrupt && GV("act") <= 0 && GV("req") <= 0 && CountOwnedOpen() > 0)
      EnterExecutionError("owned orders exist but no saved state was found. Nothing is touched; entries are suspended.");
   if (gPersistCorrupt) Notify("State files are corrupt. Entries are prohibited. Broker stops stay in place.");
   if (GV("act") > 0 && GV("tmode") != 0) EnterExecutionError("the saved sequence uses a trading mode this build does not run (Newsday)");

   if (AcknowledgeErrorAndResume && GV("err") > 0)
   {
      if (GV("req") > 0 || GV("exitp") > 0 || GV("ownunc") > 0 || (CountOwnedOpen() > 0 && GV("act") <= 0))
         Print("P3V3: acknowledgment REFUSED: an unresolved intent, exit obligation or unknown owned order remains. Resolve those first.");
      else
      {
         SV("err", 0);
         for (int s = 1; s <= 3; s++) SV(SK("fix", s), 0);
         Print("P3V3: the saved EXECUTION_ERROR was acknowledged. Reconciliation runs again; observation restarts.");
         LogEvent("ERR_ACK", 0, 0, Bid, 0, "operator acknowledged the saved execution error");
      }
   }
   gObserveUntil = TimeCurrent() + ObservationMinutes * 60;     // 30 minutes after every attach / restart; protective management is NOT delayed
   SV("specsig", SpecSignature());
   gIntentLocal = 0;
   LogBrokerSpecs();
   Persist(true);

   Print("P3V3: started build ", BUILD_TAG, " in ", (gSim ? "SIMULATION (paper positions only, isolated namespace)" : (IsTesting() ? "STRATEGY TESTER mode" : "DEMO ORDER mode")),
         ". Namespace ", gNS, ". Structure ", StructTF, "/", ConfirmTF, ", displacement ", DoubleToString(DisplacementATRMult, 2), " x ATR, buffer ", DoubleToString(StopBufferATRMult, 2),
         ", cap ", DoubleToString(MaxStopATRMult, 2), ", risk ", DoubleToString(SequenceRiskPercent, 2), "%, tick ", DoubleToString(gT, Digits), ", tick value ", DoubleToString(gV, 5),
         ", magic ", MagicNumber, ". Reserves g=", DoubleToString(ExitSlippageReserve, 2), " h=", DoubleToString(EntrySlippageReserve, 2),
         (ReservesConfirmed ? "" : " (PROVISIONAL, demo orders blocked)"));
   LogEvent("START", 0, 0, Bid, 0, "build " + BUILD_TAG + ", " + ModeText());
   Journal("START build " + BUILD_TAG + " " + ModeText());
   if (!IsTesting()) EventSetTimer(1);
   ShowStatus();
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   EventKillTimer();
   if (gKC > 0) Persist(true);
   ReleaseLock();
   Comment("");
}

void OnTimer() { Run(); ShowStatus(); }
void OnTick()  { Run(); ShowStatus(); }

void ShowStatus()
{
   if (IsTesting() && !IsVisualMode()) return;
   string seq = "none";
   if (GV("act") > 0)
      seq = ((int)GV("dir") == OP_BUY ? "BUY" : "SELL") + " | P1 " + (GV("t1") > 0 ? "open" : (GV("o1") > 0 ? "closed" : "-")) +
            " | P2 " + (GV("t2") > 0 ? "open" : (GV("o2") > 0 ? "closed" : "-")) +
            " | P3 " + (GV("t3") > 0 ? "open" : (GV("o3") > 0 ? "closed" : "-")) +
            (GV("trl") > 0 ? " | TRAILING H=" + DoubleToString(GV("trH") * gT, 2) : "") + (GV("exitp") > 0 ? " | EXIT LATCHED" : "");
   double cash = (GV("e0") > 0) ? CashSince((datetime)GV("sbase")) : 0;
   double ret = (GV("e0") > 0) ? ((Eq() - cash) - GV("e0")) / GV("e0") * 100.0 : 0;
   Comment("XAUUSD P structure EA v", BUILD_TAG, "  |  ", (gSim ? "SIMULATION (trade-disabled)" : (IsTesting() ? "TESTER" : "DEMO ORDERS")), "\n",
           "State: ", StateName(gState), (GV("err") > 0 ? "   ** ERROR LATCHED **" : ""), (GV("req") > 0 ? "   ** INTENT UNRESOLVED **" : ""), "\n",
           "Trend: M15 ", DirText(gS15.dir), ", H1 ", DirText(gS1H.dir), "   ATR ", DoubleToString(gAtr, 2), "   Spread ", DoubleToString(Ask - Bid, 2), " (max ", DoubleToString(MaxSpreadDollars, 2), ")\n",
           "Session: ", DoubleToString(ret, 2), "% of E0 ", DoubleToString(GV("e0"), 2), (GV("halt") > 0 ? "  HALTED" : ""), (GV("e0flag") == 1 ? "  [partial session]" : ""), "\n",
           "Sequence: ", seq, "\n",
           "Last risk check: planned ", DoubleToString(gPlanned, 2), " of allowed ", DoubleToString(gAllow, 2), "\n",
           "Status: ", gStatus);
}
//+------------------------------------------------------------------+
