#!/usr/bin/env python3
"""Independent reference model for XAUUSD_P_Structure v3 (final master spec v2.2).

Why this file exists
    The MQL4 EA cannot be compiled or run in the build environment. This model
    re-implements the specification's rule arithmetic in Python, using INTEGER
    TICKS for every price comparison, and checks it against the numeric examples
    written in the spec (sections B, C, E, H2). The EA runs the same vectors as
    its own SELFTEST. Agreement between two implementations written from the same
    spec is evidence of consistency, NOT evidence that the strategy is profitable
    or that the MQL4 compiles.

Conventions
    * Prices are held as integer ticks (price / tick size). Distances that are not
      whole ticks (0.4 x ATR, 0.30 trail step on a 0.05 grid ...) are carried as
      float TICKS and rounded in the direction that is LESS aggressive for the
      account only at the moment a price is produced (BUY stop floors, SELL stop
      ceils, protection target rounds toward MORE protection).
    * d = +1 for BUY, -1 for SELL.
    * Exit quote Q = Bid for BUY, Ask for SELL. Entry quote E = Ask for BUY, Bid for SELL.

Run:  python3 tests/p3_reference_model_v3.py
"""
import math
import sys

TOL = 1e-9


# --------------------------------------------------------------- tick helpers
def tk(price, T=0.01):
    """price -> integer tick count (round to nearest, used for INPUT quotes only)."""
    return int(round(price / T))


def px(ticks, T=0.01):
    return round(ticks * T, 10)


def dsgn(t):
    return 1 if t == "BUY" else -1


def floor_t(x):
    return int(math.floor(x + TOL))


def ceil_t(x):
    return int(math.ceil(x - TOL))


def ge(a, b):
    """a >= b with float-representation tolerance only."""
    return a >= b - TOL


# ------------------------------------------------------------ Q1 / Q3 stop rule
def structural_stop(t, entry_t, swing_t, atr_price, T=0.01, buffer_mult=0.4, cap_mult=2.0):
    """Return (stop_ticks, reason). stop_ticks None => reject.
    entry_t = executable prospective entry (Ask BUY / Bid SELL) in ticks."""
    d = dsgn(t)
    if atr_price is None or atr_price <= 0:
        return None, "ATR_INVALID"
    a_t = atr_price / T
    raw = swing_t - d * buffer_mult * a_t          # float ticks
    sl = floor_t(raw) if t == "BUY" else ceil_t(raw)   # BUY rounds down, SELL rounds up
    dist = d * (entry_t - sl)
    if d * (entry_t - swing_t) <= 0:
        return None, "SWING_WRONG_SIDE"
    if dist <= 0:
        return None, "STOP_WRONG_SIDE"
    if dist > cap_mult * a_t + TOL:
        return None, "DISTANCE_OVER_CAP"
    return sl, "OK"


# ---------------------------------------------------------- Q2 swing engine
class SwingEngine:
    """Confirmation-time swing grouping.

    bars: list of (close_ticks, atr_price_known_at_that_bar_close). A pivot at bar i needs
    bars i+1 and i+2 COMPLETED, so it is confirmed when bar i+2 closes and uses the ATR known then.
    """

    def __init__(self, T=0.01, disp_mult=1.0):
        self.T, self.disp = T, disp_mult
        self.closes = []
        self.acc = []            # accepted swings: dict(type, price, pivot_i, conf_i, atr, why)
        self.decisions = []      # every decision, never rewritten

    def _disp_ok(self, a, b, atr):
        return abs(a - b) >= self.disp * atr / self.T - TOL

    def add_bar(self, close_t, atr_price):
        self.closes.append(close_t)
        n = len(self.closes)
        if n < 5:
            return
        i = n - 3                      # pivot candidate: two completed bars to the right
        c = self.closes[i]
        around = [self.closes[i - 2], self.closes[i - 1], self.closes[i + 1], self.closes[i + 2]]
        typ = "H" if all(c > x for x in around) else "L" if all(c < x for x in around) else None
        if typ is None:
            return
        self._consider(typ, c, i, n - 1, atr_price)

    def _consider(self, typ, c, i, conf, atr):
        rec = dict(type=typ, price=c, pivot_i=i, conf_i=conf, atr=atr)
        if not self.acc:
            rec["why"] = "FIRST_ANCHOR"
            self.acc.append(rec)
            self.decisions.append(("ACCEPT", rec["why"], i))
            return
        last = self.acc[-1]
        if last["type"] != typ:
            if self._disp_ok(c, last["price"], atr):
                rec["why"] = "ALTERNATING_DISPLACEMENT_OK"
                self.acc.append(rec)
                self.decisions.append(("ACCEPT", rec["why"], i))
            else:
                self.decisions.append(("REJECT", "DISPLACEMENT_TOO_SMALL", i))   # never moves the anchor
            return
        more_extreme = c > last["price"] if typ == "H" else c < last["price"]
        if not more_extreme:
            self.decisions.append(("IGNORE", "SAME_TYPE_NOT_MORE_EXTREME", i))
            return
        prev_opp = self.acc[-2] if len(self.acc) >= 2 else None
        if prev_opp is not None and not self._disp_ok(c, prev_opp["price"], atr):
            self.decisions.append(("REJECT", "REPLACEMENT_FAILS_DISPLACEMENT", i))
            return
        rec["why"] = "REPLACED_MORE_EXTREME"
        self.acc[-1] = rec
        self.decisions.append(("REPLACE", rec["why"], i))

    def trend(self):
        highs = [s["price"] for s in reversed(self.acc) if s["type"] == "H"][:2]
        lows = [s["price"] for s in reversed(self.acc) if s["type"] == "L"][:2]
        if len(highs) < 2 or len(lows) < 2:
            return 0
        (h1, h2), (l1, l2) = highs, lows
        if h1 > h2 and l1 > l2:
            return 1
        if h1 < h2 and l1 < l2:
            return -1
        return 0

    def latest(self, typ):
        for s in reversed(self.acc):
            if s["type"] == typ:
                return s
        return None


# ------------------------------------------------------------ section C: money
def gross_down(d, fill_t, sl_t, g_t, h_t, lots, V, T=0.01):
    """grossDown_i = max(0, d*(F-SL)+g+h) * L * V / T  with distances in TICKS (so money = ticks*V*L)."""
    return max(0.0, d * (fill_t - sl_t) + g_t + h_t) * lots * V


def planned_risk(closed_net_losses, open_items, proposed, other_reserved=0.0):
    """closed_net_losses: iterable of realised NET P/L per closed ticket (profits never offset losses)."""
    closed = sum(max(0.0, -x) for x in closed_net_losses)
    return closed + sum(open_items) + (proposed or 0.0) + other_reserved


def risk_gate(bseq, rplanned, pct=0.01):
    rmax = pct * bseq
    return rplanned <= rmax + 1e-9, rmax


def projected_down(d, exit_quote_t, sl_t, g_t, lots, V, cost=0.0):
    """Daily-headroom projection from CURRENT quote to stop."""
    return max(0.0, d * (exit_quote_t - sl_t) + g_t) * lots * V + cost


def headroom(eq, c_net_cash, e0, floor_pct=0.95):
    eadj = eq - c_net_cash
    return eadj - floor_pct * e0


# ------------------------------------------------------------- Q13 session
def session_eval(equity, cash, e0, milestone_pct=10.0, ceiling_pct=20.0, cutoff_pct=-5.0):
    if e0 <= 0:
        return dict(ok=False, ret=None, milestone=False, halt=False, reason="E0_NOT_POSITIVE")
    ret = ((equity - cash) - e0) / e0 * 100.0
    halt_reason = "CEILING" if ret >= ceiling_pct - 1e-9 else "CUTOFF" if ret <= cutoff_pct + 1e-9 else ""
    return dict(ok=True, ret=ret, milestone=ret >= milestone_pct - 1e-9, halt=bool(halt_reason), reason=halt_reason)


# ------------------------------------------------ Q4: stage evaluation classes
PERMANENT = {"LOT_INCOMPATIBLE", "RISK_1PCT", "HEADROOM", "MARGIN", "STRESS_MARGIN",
             "STOP_INVALID", "STOP_UNAVAILABLE", "TREND_DISAGREES"}
TEMPORARY = {"SPREAD", "STALE_QUOTE", "MARKET_CLOSED", "CONTEXT_BUSY", "BROKER_STOP_FREEZE", "TRANSIENT_REJECT",
             "THROTTLE", "TRIGGER_NOT_REACHED"}


def classify(reason):
    if reason == "OK":
        return "OK"
    if reason in PERMANENT:
        return "PERM"
    if reason in TEMPORARY:
        return "TEMP"
    return "PERM"            # unknown reason fails closed (permanent for this sequence)


# ---------------------------------------------------- Q4 option C trailing
def trail_targets(t, bases, ref_t, high_t, trig_ticks, step_ticks, confirmed):
    """Cumulative target from the ORIGINAL base (never compounding rounded increments).
    high_t: favourable high-water in ticks. Returns list of target ticks, never less protective than confirmed."""
    d = dsgn(t)
    n = floor_t(high_t / trig_ticks) if high_t > 0 else 0
    out = []
    for b, c in zip(bases, confirmed):
        raw = b + d * step_ticks * n
        tgt = floor_t(raw) if t == "BUY" else ceil_t(raw)      # BUY down / SELL up = less protective rounding
        tgt = max(tgt, c) if t == "BUY" else min(tgt, c)
        out.append(tgt)
    return out, n


def in_hour_window(hour, start, end):
    if start == end:
        return False
    if start < end:
        return start <= hour < end
    return hour >= start or hour < end


# ------------------------------------------------------- Q9 intent polling
def poll_interval(elapsed_s):
    if elapsed_s < 30:
        return 2
    return 5


def intent_state(elapsed_s, definitive_reject=False, operator_proof=False, found_match=False):
    """Intent is NEVER released by elapsed time."""
    if found_match:
        return "ADOPT"
    if definitive_reject or operator_proof:
        return "CLEAR"
    return "UNRESOLVED_ALERT" if elapsed_s > 180 else "UNRESOLVED"


# ------------------------------------------------------ checksum (EA shares it)
def checksum(s):
    h = 7
    for ch in s.encode("ascii", "replace"):
        h = (h * 131 + ch) % 2147483629
    return h


# --------------------------------------------------------- sequence simulator
class Seq:
    """Tick-driven model of one sequence: staging, protection (Q6), early closure (Q5/H2),
    Option C fallback (Q4) and trailing. Gates are injected; arithmetic is integer ticks."""

    def __init__(self, t, T=0.01, trig=1.60, protect=0.25, trail_trig=0.60, trail_step=0.30,
                 abandon_s=900, throttle_s=10, gate=None, modify_ok=None, emergency=None):
        self.t, self.T, self.d = t, T, dsgn(t)
        self.trig_t, self.prot_t = trig / T, protect / T
        self.tt_t, self.ts_t = trail_trig / T, trail_step / T
        self.abandon_s, self.throttle_s = abandon_s, throttle_s
        self.gate = gate or (lambda stage, q: "OK")
        self.modify_ok = modify_ok or (lambda stage, target: True)
        self.emergency = emergency or {}
        self.pos = {}                      # stage -> dict(fill, sl, open, prot)
        self.closed = {}                   # stage -> (reason, price)
        self.mode = "STAGING"              # STAGING | TRAILING_ONLY | EXIT_LATCHED | FINISHED
        self.exit_why = ""
        self.R = None
        self.H = 0.0
        self.base = {}
        self.timer_start = None
        self.last_eval = None
        self.events = []

    # --- helpers
    def ev(self, now, what):
        self.events.append((now, what))

    def exit_q(self, bid, ask):
        return tk(bid, self.T) if self.t == "BUY" else tk(ask, self.T)

    def entry_q(self, bid, ask):
        return tk(ask, self.T) if self.t == "BUY" else tk(bid, self.T)

    def survivors(self):
        return [s for s in sorted(self.pos) if self.pos[s]["open"]]

    def _protective(self, a, b):
        return max(a, b) if self.t == "BUY" else min(a, b)

    def _crossed(self, sl, bid, ask):
        return (tk(bid, self.T) <= sl) if self.t == "BUY" else (tk(ask, self.T) >= sl)

    # --- open
    def open_stage(self, stage, bid, ask, now, lots=None):
        f = self.entry_q(bid, ask)
        sl = self.emergency.get(stage)
        assert sl is not None, "emergency stop required for stage %d" % stage
        self.pos[stage] = dict(fill=f, sl=tk(sl, self.T), open=True, prot=False)
        self.ev(now, "OPEN P%d fill=%.2f sl=%.2f" % (stage, px(f, self.T), sl))

    # --- main event
    def on_quote(self, bid, ask, now):
        if self.mode == "FINISHED":
            return
        q = self.exit_q(bid, ask)
        # 1 stop hits
        for s in self.survivors():
            if self._crossed(self.pos[s]["sl"], bid, ask):
                self.pos[s]["open"] = False
                self.closed[s] = ("STOP", q)
                self.ev(now, "STOP_HIT P%d at %.2f" % (s, px(q, self.T)))
                if self.mode == "STAGING":      # Q5/H2: any required stage closing before durable trailing latch
                    self.mode = "EXIT_LATCHED"
                    self.exit_why = "EARLY_CLOSURE_P%d" % s
        if self.mode == "EXIT_LATCHED":
            for s in self.survivors():
                self.pos[s]["open"] = False
                self.closed[s] = ("EXIT_CLOSE", q)
                self.ev(now, "EXIT_CLOSE P%d at %.2f" % (s, px(q, self.T)))
            self.mode = "FINISHED"
            return
        if not self.survivors():
            self.mode = "FINISHED"
            return
        if self.mode == "TRAILING_ONLY":
            self._trail(bid, ask, now, q)
            return
        # 2 protection (Q6): newest unprotected open stage once its OWN favourable move >= trigger
        for s in reversed(self.survivors()):
            p = self.pos[s]
            if p["prot"]:
                break
            if self.d * (q - p["fill"]) >= self.trig_t - TOL:
                self._protect(s, q, now)
            break
        # 3 next stage / fallback
        self._next_stage(bid, ask, now, q)

    def _protect(self, s, q, now):
        p = self.pos[s]
        raw = p["fill"] + self.d * self.prot_t
        target = ceil_t(raw) if self.t == "BUY" else floor_t(raw)       # at least +0.25
        if not self.modify_ok(s, target):
            self.ev(now, "PROTECT_REJECTED P%d target=%.2f (emergency stop retained)" % (s, px(target, self.T)))
            return
        # align every earlier survivor to the same level or better (never loosen)
        ok_all = True
        for e in self.survivors():
            if e == s:
                continue
            if not self.modify_ok(e, target):
                ok_all = False
                continue
            self.pos[e]["sl"] = self._protective(self.pos[e]["sl"], target)
        p["sl"] = self._protective(p["sl"], target)
        if not ok_all:
            self.ev(now, "ALIGN_PARTIAL P%d" % s)
            return
        p["prot"] = True
        self.timer_start = now
        self.ev(now, "PROTECTED P%d sl=%.2f all aligned" % (s, px(p["sl"], self.T)))

    def _all_protected_aligned(self):
        sv = self.survivors()
        if not sv or not all(self.pos[s]["prot"] for s in sv):
            return False
        lv = {self.pos[s]["sl"] for s in sv}
        return len(lv) == 1

    def _next_stage(self, bid, ask, now, q):
        sv = self.survivors()
        nxt = max(self.pos) + 1 if self.pos else 1
        last = self.pos[max(self.pos)]
        if not (last["open"] and last["prot"] and self._all_protected_aligned()):
            return
        if nxt > 3:                                   # all three protected and aligned -> irreversible trailing
            self._to_trailing(bid, ask, now, q, "ALL_THREE_PROTECTED")
            return
        # 15-minute abandonment is judged first and needs no gate evaluation (spec Q4)
        if self.timer_start is not None and now - self.timer_start >= self.abandon_s:
            self._to_trailing(bid, ask, now, q, "TIMEOUT_15MIN")
            return
        # full eligibility evaluation at most every throttle_s seconds (spec Q9)
        if self.last_eval is not None and now - self.last_eval < self.throttle_s:
            return
        self.last_eval = now
        reason = self.gate(nxt, q)
        cls = classify(reason) if reason != "OK" else "OK"
        if cls == "PERM":
            self._to_trailing(bid, ask, now, q, "PERMANENT:" + reason)
            return
        if self.d * (q - last["fill"]) < self.trig_t - TOL:
            return                                                       # trigger must hold at the attempt
        if cls == "TEMP":
            self.ev(now, "BLOCKED_TEMP P%d %s" % (nxt, reason))
            return
        self.open_stage(nxt, bid, ask, now)
        self.timer_start = None

    def _to_trailing(self, bid, ask, now, q, why):
        self.mode = "TRAILING_ONLY"
        self.R = q
        self.H = 0.0
        self.base = {s: self.pos[s]["sl"] for s in self.survivors()}
        self.ev(now, "TRAILING_ONLY (%s) R=%.2f bases=%s" % (why, px(q, self.T), {k: px(v, self.T) for k, v in self.base.items()}))

    def _trail(self, bid, ask, now, q):
        self.H = max(self.H, self.d * (q - self.R), 0.0)        # persisted BEFORE any modify
        sv = self.survivors()
        bases = [self.base[s] for s in sv]
        conf = [self.pos[s]["sl"] for s in sv]
        tg, n = trail_targets(self.t, bases, self.R, self.H, self.tt_t, self.ts_t, conf)
        for s, target in zip(sv, tg):
            cur = self.pos[s]["sl"]
            better = target > cur if self.t == "BUY" else target < cur
            if not better:
                continue
            crossed = (target >= q) if self.t == "BUY" else (target <= q)
            if crossed:                                          # desired stop already behind price -> close at market
                self.pos[s]["open"] = False
                self.closed[s] = ("TRAIL_CROSSED_CLOSE", q)
                self.ev(now, "TRAIL_CROSSED_CLOSE P%d target=%.2f quote=%.2f" % (s, px(target, self.T), px(q, self.T)))
                continue
            if self.modify_ok(s, target):
                self.pos[s]["sl"] = target
                self.ev(now, "TRAIL P%d -> %.2f (n=%d)" % (s, px(target, self.T), n))
        if not self.survivors():
            self.mode = "FINISHED"


# ===================================================================== tests
RESULTS = []


def check(name, cond):
    RESULTS.append((name, bool(cond)))


def run_path(seq, quotes, t0=0):
    for i, (bid, ask) in enumerate(quotes):
        seq.on_quote(bid, ask, t0 + i * 11)
    return seq


def make_swing_engine(pattern, atr, T=0.01):
    se = SwingEngine(T)
    for c in pattern:
        se.add_bar(tk(c, T), atr)
    return se


def tests():
    T = 0.01
    # ---- float defect the integer-tick arithmetic fixes (v2.00 used float compare)
    check("Float defect shown: (4003.60-4002.00)>=1.60 is False in floats", not ((4003.60 - 4002.00) >= 1.60))
    check("Tick-integer compare is True", tk(4003.60) - tk(4002.00) >= tk(1.60))

    # ---- Q1 / acceptance 1
    s, r = structural_stop("BUY", tk(4000), tk(3995), 3.0)
    check("A1 BUY swing 3995 ATR3 -> raw SL 3993.80 distance 6.20 reject", s is None and r == "DISTANCE_OVER_CAP")
    s, r = structural_stop("BUY", tk(4000), tk(3995.20), 3.0)
    check("A1 BUY swing 3995.20 -> SL 3994.00 distance 6.00 pass", s == tk(3994.00) and r == "OK")
    s, r = structural_stop("SELL", tk(4000), tk(4005), 3.0)
    check("A1 SELL swing 4005 -> 4006.20 reject", s is None and r == "DISTANCE_OVER_CAP")
    s, r = structural_stop("SELL", tk(4000), tk(4004.80), 3.0)
    check("A1 SELL swing 4004.80 -> 4006.00 pass", s == tk(4006.00) and r == "OK")
    check("A1 BUY swing above entry rejected (wrong side)", structural_stop("BUY", tk(4000), tk(4001), 3.0)[1] == "SWING_WRONG_SIDE")
    check("A1 zero ATR rejected", structural_stop("BUY", tk(4000), tk(3995), 0.0)[1] == "ATR_INVALID")
    # tick rounding pushing distance over the cap: ATR 3.00 swing 3994.001? use coarse tick 0.10
    s, r = structural_stop("BUY", tk(4000, 0.10), tk(3995.20, 0.10), 3.0, T=0.10)
    check("A1 coarse tick grid: 3995.20-1.2=3994.00 pass on 0.10 tick", s == tk(3994.00, 0.10))
    s, r = structural_stop("BUY", tk(4000, 0.10), tk(3995.20, 0.10), 3.04, T=0.10)
    check("A1 rounding down by tick pushes over cap -> reject (raw 3993.984 -> 3993.9 dist 6.1 > 6.08)", s is None and r == "DISTANCE_OVER_CAP")

    # ---- Q2 / acceptance 2 : displacement 2.99 reject, 3.00 accept (ATR 3)
    def swings(h1, l1, atr=3.0, pad=None):
        # build closes: low pivot then high pivot; each pivot strictly beyond its 4 neighbours
        base = [100, 99, 98, 99, 100]   # 5 bars: pivot low at idx 2 (98)
        return base
    def two_pivot(low, high, atr=3.0):
        # closes making a low pivot at `low`, then a high pivot at `high` (sequence of 11 bars)
        seq = [low + 2, low + 1, low, low + 1, low + 2]
        seq += [low + 1.5, (low + high) / 2, high, (low + high) / 2, low + 1.5]
        return seq
    se = SwingEngine()
    for c in two_pivot(4000.0, 4002.99):
        se.add_bar(tk(c), 3.0)
    check("A2 opposing movement 2.99 with ATR 3 -> high REJECTED, anchor stays", len(se.acc) == 1 and se.acc[0]["type"] == "L" and se.decisions[-1][1] == "DISPLACEMENT_TOO_SMALL")
    se = SwingEngine()
    for c in two_pivot(4000.0, 4003.00):
        se.add_bar(tk(c), 3.0)
    check("A2 opposing movement 3.00 accepted (exact threshold, tick-integer)", len(se.acc) == 2)
    se = SwingEngine()
    for c in two_pivot(4000.0, 4004.00):
        se.add_bar(tk(c), 3.0)
    check("A2 opposing movement 4.00 accepted", len(se.acc) == 2)
    se = SwingEngine()
    for c in [4004, 4005, 4006, 4005, 4004, 4003, 4002, 4001, 4002, 4003]:   # high pivot 4006, then low pivot 4001 (5.00 lower)
        se.add_bar(tk(c), 3.0)
    check("A2 mirror: high then low 5.00 apart accepted", len(se.acc) == 2 and se.acc[0]["type"] == "H" and se.acc[1]["type"] == "L")
    se = SwingEngine()
    for c in [4004, 4005, 4006, 4005, 4004, 4004.5, 4004, 4003.01, 4004, 4005]:  # low 2.99 below the high
        se.add_bar(tk(c), 3.0)
    check("A2 mirror: high then low 2.99 apart REJECTED", len(se.acc) == 1 and se.decisions[-1][1] == "DISPLACEMENT_TOO_SMALL")
    se = SwingEngine()
    for c in [101, 100.5, 100, 100.5, 100]:                 # tie: centre equals a neighbour
        se.add_bar(tk(c), 3.0)
    check("A2 tie pivot rejected (needs strictly lower than all four)", len(se.acc) == 0)
    se = SwingEngine()
    for c in [102, 101, 100, 101]:
        se.add_bar(tk(c), 3.0)
    check("A2 no right-hand completed bars => no confirmation", len(se.acc) == 0)
    # same-type more extreme replaces without extra swing; rejected candidate never resets anchor
    se = SwingEngine()
    for c in [4002, 4001, 4000, 4001, 4002, 4001.5, 4001, 3999, 4001, 4002]:   # two lows 4000 then 3999
        se.add_bar(tk(c), 3.0)
    check("A2 same-type more extreme low replaces anchor (first anchor, no displacement test)", len(se.acc) == 1 and se.acc[0]["price"] == tk(3999))

    # ---- Q2 replay identical to online chronology
    seq_closes = [4005, 4004, 4003, 4004, 4005, 4007, 4009, 4012, 4009, 4007, 4006, 4005, 4004, 4006, 4008, 4011, 4009, 4008]
    a = SwingEngine(); b = SwingEngine()
    for c in seq_closes:
        a.add_bar(tk(c), 3.0)
    for c in seq_closes:
        b.add_bar(tk(c), 3.0)
    check("A2 replay produces identical decisions (deterministic, confirmation-time ATR)", a.decisions == b.decisions and a.acc == b.acc)

    # ---- trend rule (two highs + two lows, equal => WAIT)
    se = SwingEngine()
    se.acc = [dict(type="L", price=100), dict(type="H", price=110), dict(type="L", price=104), dict(type="H", price=116)]
    check("Trend BUY: HH+HL", se.trend() == 1)
    se.acc = [dict(type="H", price=116), dict(type="L", price=104), dict(type="H", price=110), dict(type="L", price=98)]
    check("Trend SELL: LH+LL", se.trend() == -1)
    se.acc = [dict(type="L", price=100), dict(type="H", price=110), dict(type="L", price=104), dict(type="H", price=110)]
    check("Trend WAIT: equal highs", se.trend() == 0)
    se.acc = [dict(type="L", price=100), dict(type="H", price=110)]
    check("Trend WAIT: only one high and one low", se.trend() == 0)

    # ---- spec timeline BUY (exact thresholds)
    em = {1: 3998.00, 2: 4000.00, 3: 4002.00}
    sq = Seq("BUY", emergency=em)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    check("E BUY P1 fill 4000.20", sq.pos[1]["fill"] == tk(4000.20))
    sq.on_quote(4001.79, 4001.99, 11)
    check("E BUY bid 4001.79 (1.59 above fill): no protection", not sq.pos[1]["prot"])
    sq.on_quote(4001.80, 4002.00, 22)
    check("E BUY bid 4001.80: P1 SL 4000.45 verified", sq.pos[1]["prot"] and sq.pos[1]["sl"] == tk(4000.45))
    check("E BUY P2 fill 4002.00", 2 in sq.pos and sq.pos[2]["fill"] == tk(4002.00))
    sq.on_quote(4003.60, 4003.80, 33)
    check("E BUY bid 4003.60: P2 SL 4002.25 and P1 aligned", sq.pos[2]["sl"] == tk(4002.25) and sq.pos[1]["sl"] == tk(4002.25))
    check("E BUY P3 fill 4003.80", 3 in sq.pos and sq.pos[3]["fill"] == tk(4003.80))
    sq.on_quote(4005.40, 4005.60, 44)
    check("E BUY bid 4005.40: P3 SL 4004.05 all aligned", all(sq.pos[s]["sl"] == tk(4004.05) for s in (1, 2, 3)))
    check("E BUY trail transition R=4005.40 (TRAILING_ONLY)", sq.mode == "TRAILING_ONLY" and sq.R == tk(4005.40))
    sq.on_quote(4006.00, 4006.20, 55)
    check("E BUY bid 4006.00: all SL 4004.35", all(sq.pos[s]["sl"] == tk(4004.35) for s in (1, 2, 3)))
    sq.on_quote(4006.60, 4006.80, 66)
    check("E BUY bid 4006.60: all SL 4004.65", all(sq.pos[s]["sl"] == tk(4004.65) for s in (1, 2, 3)))
    sq.on_quote(4005.00, 4005.20, 77)
    check("E BUY retrace never loosens or resets high-water", all(sq.pos[s]["sl"] == tk(4004.65) for s in (1, 2, 3)) and sq.H == tk(4006.60) - tk(4005.40))

    # ---- original-notes overshoot ticks (4003.70 / 4005.60): fills 4003.90, R 4005.60
    sq = Seq("BUY", emergency=em)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.on_quote(4003.70, 4003.90, 22)
    check("E overshoot: P3 fill 4003.90 when P2 trigger ticks at 4003.70", sq.pos[3]["fill"] == tk(4003.90))
    sq.on_quote(4005.60, 4005.80, 33)
    check("E overshoot: R = 4005.60", sq.R == tk(4005.60))
    sq.on_quote(4006.19, 4006.39, 44)
    unmoved = sq.pos[1]["sl"]
    sq.on_quote(4006.20, 4006.40, 55)
    check("E overshoot: first trail step at 4006.20 only (never mix references)", sq.pos[1]["sl"] == unmoved + 30 and unmoved == tk(4004.15))

    # ---- SELL mirror
    em_s = {1: 4002.00, 2: 4000.00, 3: 3998.00}
    sq = Seq("SELL", emergency=em_s)
    sq.open_stage(1, 3999.80, 4000.00, 0)
    sq.on_quote(3998.00, 3998.20, 11)
    check("E SELL ask 3998.20: P1 SL 3999.55, P2 fill 3998.00", sq.pos[1]["sl"] == tk(3999.55) and sq.pos[2]["fill"] == tk(3998.00))
    sq.on_quote(3996.20, 3996.40, 22)
    check("E SELL ask 3996.40: P2 SL 3997.75, P1 aligned, P3 fill 3996.20", sq.pos[2]["sl"] == tk(3997.75) and sq.pos[1]["sl"] == tk(3997.75) and sq.pos[3]["fill"] == tk(3996.20))
    sq.on_quote(3994.40, 3994.60, 33)
    check("E SELL ask 3994.60: P3 SL 3995.95 all aligned, R=3994.60", all(sq.pos[s]["sl"] == tk(3995.95) for s in (1, 2, 3)) and sq.R == tk(3994.60))
    sq.on_quote(3993.80, 3994.00, 44)
    check("E SELL ask 3994.00: SL 3995.65", all(sq.pos[s]["sl"] == tk(3995.65) for s in (1, 2, 3)))
    sq.on_quote(3993.20, 3993.40, 55)
    check("E SELL ask 3993.40: SL 3995.35", all(sq.pos[s]["sl"] == tk(3995.35) for s in (1, 2, 3)))

    # ---- A4 Option C
    # P1 protected, P2 permanent risk reject => trailing-only with P1 base and current quote
    sq = Seq("BUY", emergency=em, gate=lambda stage, q: "RISK_1PCT")
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    check("A4 permanent P2 risk reject => TRAILING_ONLY with P1 base", sq.mode == "TRAILING_ONLY" and sq.base == {1: tk(4000.45)} and sq.R == tk(4001.80))
    sq.on_quote(4003.00, 4003.20, 22)
    check("A4 no later P2 even if risk later improves", 2 not in sq.pos)
    # temporary spread reject recovers within timeout
    state = {"n": 0}
    def spread_gate(stage, q):
        state["n"] += 1
        return "SPREAD" if state["n"] <= 2 else "OK"
    sq = Seq("BUY", emergency=em, gate=spread_gate)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    for i, (b, a) in enumerate([(4001.80, 4002.00), (4001.85, 4002.05), (4001.90, 4002.10), (4001.95, 4002.15)]):
        sq.on_quote(b, a, 11 + i * 11)
    check("A4 temporary spread block recovers within timeout => P2 opened", 2 in sq.pos and sq.mode == "STAGING")
    # temporary block persists >= 15 minutes => trailing-only
    sq = Seq("BUY", emergency=em, gate=lambda s_, q: "SPREAD")
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 100)
    sq.on_quote(4002.00, 4002.20, 100 + 899)
    check("A4 temp block at 899 s: still staging", sq.mode == "STAGING")
    sq.on_quote(4002.00, 4002.20, 100 + 900)
    check("A4 temp block at 900 s: trailing-only (abandon)", sq.mode == "TRAILING_ONLY")
    # protected stage retraces before first add attempt; timer still runs
    sq = Seq("BUY", emergency=em)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.pos[1]["prot"] = True
    sq.pos[1]["sl"] = tk(4000.45)
    sq.timer_start = 0
    sq.on_quote(4001.00, 4001.20, 600)       # retraced below trigger, no add
    check("H2 protected stage retraced before first add: no P2", 2 not in sq.pos)
    sq.on_quote(4001.00, 4001.20, 900)
    check("H2 timer from protection-verified time runs even without attempts => trailing-only", sq.mode == "TRAILING_ONLY")
    # protected P1, quote falls below trigger => no addition even though protection is latched
    sq = Seq("BUY", emergency=em, throttle_s=0)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.pos[1].update(prot=True, sl=tk(4000.45)); sq.timer_start = 0
    sq.on_quote(4001.50, 4001.70, 11)
    check("A6 favourable move 1.30 < 1.60 => no P2 although P1 protection latched", 2 not in sq.pos)
    sq.on_quote(4001.80, 4002.00, 22)
    check("A6 trigger regained => P2 allowed", 2 in sq.pos)
    # high-water jump 1.80 => three steps
    sq = Seq("BUY", emergency=em, gate=lambda s_, q: "RISK_1PCT")
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)           # protected, trailing R=4001.80 base 4000.45
    sq.on_quote(4003.60, 4003.80, 22)           # +1.80 => 3 steps
    check("A4 high-water jump 1.80 => three steps cumulative (4000.45+0.90)", sq.pos[1]["sl"] == tk(4001.35))
    sq.on_quote(4002.00, 4002.20, 33)
    check("A4 retrace never resets", sq.pos[1]["sl"] == tk(4001.35) and sq.H == 180)
    # failed modify is not counted as confirmed
    calls = {"fail": True}
    def mod_ok(stage, target):
        return not (calls["fail"] and target > tk(4000.45))
    sq = Seq("BUY", emergency=em, gate=lambda s_, q: "RISK_1PCT", modify_ok=lambda st, tg: True if tg <= tk(4000.45) else mod_ok(st, tg))
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.on_quote(4002.50, 4002.70, 22)           # +0.70 => 1 step, broker rejects
    check("A4 failed trailing modify remains pending, stop not falsely advanced", sq.pos[1]["sl"] == tk(4000.45))
    calls["fail"] = False
    sq.on_quote(4002.50, 4002.70, 33)
    check("A4 retry succeeds later, cumulative step applied once", sq.pos[1]["sl"] == tk(4000.75))
    # crossed desired stop => exit
    sq = Seq("BUY", emergency=em, gate=lambda s_, q: "RISK_1PCT")
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.H = 100000                                # forced absurd high-water: desired stop above price
    sq.on_quote(4001.80, 4002.00, 22)
    check("A4 crossed desired stop => position closed at market (exit), not pretend filled", sq.closed.get(1, ("",))[0] == "TRAIL_CROSSED_CLOSE")

    # ---- A5 early closure
    sq = Seq("BUY", emergency=em)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)           # P1 protected, P2 open (unprotected)
    sq.on_quote(3997.90, 3998.10, 22)           # P1 stop is 4000.45 -> hit; P2 stop 4000.00 -> hit too, both close
    check("A5 P1 closes while P2 active => no additions, sequence finishes", sq.mode == "FINISHED" and 3 not in sq.pos)
    sq = Seq("BUY", emergency={1: 3990.00, 2: 4000.00, 3: 4003.00})
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.on_quote(4003.60, 4003.80, 22)           # P2 protected 4002.25 aligned; P3 open unprotected, emergency 4003.00
    sq.on_quote(4002.90, 4003.10, 33)           # P3 emergency hit (4003.00) before protection; P1/P2 stops 4002.25 still alive
    check("H2 P3 stops before protection while P1/P2 survive => survivors settled", sq.mode == "FINISHED" and sq.closed.get(1, ("",))[0] == "EXIT_CLOSE" and sq.closed.get(2, ("",))[0] == "EXIT_CLOSE")
    # after trailing latch a survivor stopping does not close the others
    sq = Seq("BUY", emergency=em)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.on_quote(4003.60, 4003.80, 22)
    sq.on_quote(4005.40, 4005.60, 33)
    sq.pos[1]["sl"] -= 1000                       # simulate an individually different stop
    sq.pos[3]["sl"] = tk(4006.90)                  # P3 stop above price => hit
    sq.on_quote(4005.50, 4005.70, 44)
    check("H2/Q5 after trailing latch one survivor stopping does not force others closed", sq.pos[1]["open"] and sq.pos[2]["open"] and not sq.pos[3]["open"] and sq.mode == "TRAILING_ONLY")

    # ---- A6 stop/freeze rejection => retain emergency stop, no addition
    sq = Seq("BUY", emergency=em, modify_ok=lambda st, tg: False)
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    check("A6 broker refuses +0.25 => emergency stop kept, no P2", sq.pos[1]["sl"] == tk(3998.00) and 2 not in sq.pos and not sq.pos[1]["prot"])
    # partial alignment => no addition until all confirmed
    sq = Seq("BUY", emergency=em, modify_ok=lambda st, tg: st != 1 or tg <= tk(4000.45))
    sq.open_stage(1, 4000.00, 4000.20, 0)
    sq.on_quote(4001.80, 4002.00, 11)
    sq.on_quote(4003.60, 4003.80, 22)           # P2 protected needs P1 -> 4002.25 which broker refuses
    check("A6 partial alignment (P1 modify refused) => P2 not marked protected, no P3", not sq.pos[2]["prot"] and 3 not in sq.pos)

    # ---- A15 risk formula
    rp = planned_risk([-20.0], [30.0], 45.0, 0.0) + 6.0
    ok, rmax = risk_gate(10000, rp)
    check("A15 Bseq 10000: closed 20 + open 30 + proposed 45 + costs 6 = 101 => reject", abs(rp - 101.0) < 1e-9 and not ok and abs(rmax - 100.0) < 1e-9)
    ok, _ = risk_gate(10000, 100.0)
    check("A15 exactly 100 passes the risk gate (inclusive)", ok)
    rp = planned_risk([-20.0, +50.0], [30.0], 45.0, 0.0) + 6.0
    check("A15 winning realised ticket does not offset the loser", abs(rp - 101.0) < 1e-9)
    check("C P3 alone: 0.10 lots, $6.00 stop at $5000 => $60 > $50 reject", not risk_gate(5000, gross_down(1, tk(4000), tk(3994), 0, 0, 0.10, 1.0))[0])
    check("C P1 0.04 lots 6.00 stop = $24", abs(gross_down(1, tk(4000), tk(3994), 0, 0, 0.04, 1.0) - 24.0) < 1e-9)
    check("C slippage reserves g,h widen downside (g=30,h=20 ticks on 0.04 lots)", abs(gross_down(1, tk(4000), tk(3994), 30, 20, 0.04, 1.0) - 0.04 * (600 + 50)) < 1e-9)
    check("C non-USD: tick value 0.9 scales money", abs(gross_down(1, tk(4000), tk(3994), 0, 0, 0.04, 0.9) - 21.6) < 1e-9)
    check("C different tick grid 0.05: ticks scale, money identical", abs(gross_down(1, tk(4000, 0.05), tk(3994, 0.05), 0, 0, 0.04, 5.0) - 24.0) < 1e-9)
    check("C open profitable stop => downside 0 (never negative)", gross_down(1, tk(4000), tk(4001), 0, 0, 0.10, 1.0) == 0.0)

    # ---- daily headroom
    check("H headroom: equity 10000, E0 10000 => 500", abs(headroom(10000, 0, 10000) - 500.0) < 1e-9)
    check("H headroom after +1000 deposit and equity 11000 => 500", abs(headroom(11000, 1000, 10000) - 500.0) < 1e-9)
    check("H projected downside from CURRENT quote (bid 4003.00 to stop 4000.45, 0.04 lots) = 255 ticks x 0.04 = 10.20", abs(projected_down(1, tk(4003.00), tk(4000.45), 0, 0.04, 1.0) - 10.2) < 1e-9)
    check("H projected downside is 0 once the stop is beyond the quote (stop above bid for BUY)", projected_down(1, tk(4003.00), tk(4004.00), 0, 0.04, 1.0) == 0.0)
    check("H projected downside of open P1 with stop below quote is positive", projected_down(1, tk(4003.00), tk(3998.00), 0, 0.04, 1.0) == 5.00 * 100 * 0.04)

    # ---- A13 session
    for eq, cash, label, exp in [(11000, 0, "milestone only", (True, False)), (12000, 0, "ceiling halt", (True, True)),
                                 (9500, 0, "cutoff halt", (False, True)), (13000, 1000, "deposit-adjusted 12000 halt", (True, True)),
                                 (10999, 0, "just below milestone 10999", (False, False)), (9501, 0, "-4.99% no halt", (False, False))]:
        r = session_eval(eq, cash, 10000)
        check("A13 E0=10000 equity %s (%s)" % (eq, label), (r["milestone"], r["halt"]) == exp)
    check("A13 E0 must be positive", not session_eval(100, 0, 0)["ok"])

    # ---- A11 intent
    check("A11 poll 2 s in first 30 s", poll_interval(0) == 2 and poll_interval(29) == 2)
    check("A11 poll 5 s from 30 s to 180 s and afterwards", poll_interval(30) == 5 and poll_interval(179) == 5 and poll_interval(500) == 5)
    check("A11 elapsed 181 s alone never clears the intent", intent_state(181) == "UNRESOLVED_ALERT")
    check("A11 broker fills at 181 s => adopt, never duplicate", intent_state(181, found_match=True) == "ADOPT")
    check("A11 definitive broker rejection clears", intent_state(5, definitive_reject=True) == "CLEAR")
    check("A11 timeout alone with no evidence is never CLEAR", intent_state(10 ** 6) != "CLEAR")

    # ---- Q4 classification
    check("Q4 SPREAD temporary", classify("SPREAD") == "TEMP")
    check("Q4 RISK_1PCT permanent", classify("RISK_1PCT") == "PERM")
    check("Q4 TREND_DISAGREES permanent", classify("TREND_DISAGREES") == "PERM")
    check("Q4 unknown reason fails closed (permanent)", classify("???") == "PERM")

    # ---- trail targets: non-representable increments (0.05 tick grid) and no compounding
    t_, n_ = trail_targets("BUY", [tk(4004.05, 0.05)], tk(4005.40, 0.05), 12, 12, 6.0, [tk(4004.05, 0.05)])
    check("H2 0.05 tick grid: 0.60=12 ticks, 0.30=6 ticks, one step => +6 ticks", t_ == [tk(4004.05, 0.05) + 6] and n_ == 1)
    t_, n_ = trail_targets("BUY", [tk(4004.05, 0.10)], tk(4005.40, 0.10), 6, 6, 3.0, [tk(4004.05, 0.10)])
    check("H2 0.10 tick grid: 0.30 = 3 ticks exact", t_[0] == tk(4004.05, 0.10) + 3)
    t_, n_ = trail_targets("BUY", [4000], 0, 20, 6, 2.5, [4000])
    check("H2 non-representable step 2.5 ticks: cumulative from base then floor (3 steps => 7.5 -> 4007, not 4006)", t_ == [4007] and n_ == 3)
    t_, n_ = trail_targets("SELL", [4000], 0, 20, 6, 2.5, [4000])
    check("H2 SELL non-representable: ceil toward less protective (4000-7.5 -> 3993)", t_ == [3993])
    t_, n_ = trail_targets("BUY", [4000], 0, 20, 6, 2.5, [4009])
    check("H2 target never less protective than the confirmed stop", t_ == [4009])

    # ---- New York block (user overlay)
    check("NY window 19-02 wraps midnight", all(in_hour_window(h, 19, 2) for h in (19, 23, 0, 1)) and not any(in_hour_window(h, 19, 2) for h in (2, 10, 18)))
    check("hour window without wrap, and empty window", in_hour_window(15, 15, 19) and not in_hour_window(19, 15, 19) and not in_hour_window(5, 7, 7))

    # ---- journal checksum determinism
    check("Checksum is deterministic and sensitive", checksum("a|1") == checksum("a|1") and checksum("a|1") != checksum("a|2"))


def main():
    tests()
    fails = [n for n, ok in RESULTS if not ok]
    for n, ok in RESULTS:
        print(("PASS  " if ok else "FAIL  ") + n)
    print("\n%d checks, %d passed, %d failed" % (len(RESULTS), len(RESULTS) - len(fails), len(fails)))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
