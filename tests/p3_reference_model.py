#!/usr/bin/env python3
"""Reference model and tests for XAUUSD_P_Structure (master spec v1.0).

The MQL4 bot cannot be compiled or run in the build environment, so this file
re-implements the same rule arithmetic in Python and checks it against the
numeric examples written in the specification. The bot runs the same vectors
as its own SELFTEST on start-up (Journal: "SELFTEST PASS").

All distances are XAU/USD PRICE movements, not account dollars.

Run:  python3 tests/p3_reference_model.py
"""
import math
import random
import sys


def d(t):
    return 1.0 if t == "BUY" else -1.0


def trigger_price(t, entry, trig):
    return entry + d(t) * trig


def profit_stop_price(t, entry, protect):
    return entry + d(t) * protect


def emergency_stop_price(t, swing, atr, mult):
    return swing - mult * atr if t == "BUY" else swing + mult * atr


def trail_steps_done(t, ref, px, trig):
    return int(math.floor(d(t) * (px - ref) / trig + 1e-9))


def trail_target(t, base, n, step):
    return base + d(t) * step * n


def money_for_move(move, lots, tick_size, tick_value):
    return move / tick_size * tick_value * lots


def group_swings(cl, lookback, min_move, step_min=0.0):
    """Port of GroupSwings(). cl[s] = close at shift s (s=1 newest completed)."""
    acc = []  # [price, type]
    for s in range(lookback, 2, -1):
        c, a1, a2, b1, b2 = cl[s], cl[s + 1], cl[s + 2], cl[s - 1], cl[s - 2]
        y = 1 if (c > a1 and c > a2 and c > b1 and c > b2) else -1 if (c < a1 and c < a2 and c < b1 and c < b2) else 0
        if not y:
            continue
        if not acc:
            acc.append([c, y])
        elif acc[-1][1] == y:
            if (y == 1 and c > acc[-1][0]) or (y == -1 and c < acc[-1][0]):
                acc[-1][0] = c
        elif abs(c - acc[-1][0]) >= min_move:
            acc.append([c, y])
    highs = [p for p, t in reversed(acc) if t == 1][:2]
    lows = [p for p, t in reversed(acc) if t == -1][:2]
    if len(highs) < 2 or len(lows) < 2:
        return 0
    (h1, h2), (l1, l2) = highs, lows
    if h1 - h2 > step_min and l1 - l2 > step_min:
        return 1
    if h2 - h1 > step_min and l2 - l1 > step_min:
        return -1
    return 0


def build_series(n, up_step, up_bars, down_step, down_bars, start):
    ser = [start]
    px = start
    while len(ser) < n:
        for _ in range(up_bars):
            if len(ser) < n:
                px += up_step
                ser.append(px)
        for _ in range(down_bars):
            if len(ser) < n:
                px -= down_step
                ser.append(px)
    cl = [0.0] * (n + 3)
    for s in range(1, n + 1):
        cl[s] = ser[n - s]
    for z in range(n + 1, n + 3):
        cl[z] = ser[0]
    return cl


def near(a, b, tol=1e-6):
    return abs(a - b) < tol


# ---------------------------------------------------------------- spec vectors
def spec_vectors():
    r = []
    r.append(("BUY trigger 4000.00 + 1.60 = 4001.60", near(trigger_price("BUY", 4000.00, 1.60), 4001.60)))
    r.append(("BUY profit stop 4000.00 + 0.25 = 4000.25", near(profit_stop_price("BUY", 4000.00, 0.25), 4000.25)))
    r.append(("SELL trigger 4000.00 - 1.60 = 3998.40", near(trigger_price("SELL", 4000.00, 1.60), 3998.40)))
    r.append(("SELL profit stop 4000.00 - 0.25 = 3999.75", near(profit_stop_price("SELL", 4000.00, 0.25), 3999.75)))
    r.append(("Emergency stop BUY swing 4000 ATR 4 -> 3998.40", near(emergency_stop_price("BUY", 4000.00, 4.0, 0.4), 3998.40)))
    r.append(("Emergency stop SELL swing 4000 ATR 4 -> 4001.60", near(emergency_stop_price("SELL", 4000.00, 4.0, 0.4), 4001.60)))
    for px, n in [(4005.39, 0), (4005.40, 1), (4006.00, 2), (4006.60, 3), (4007.30, 4)]:
        r.append((f"Trail ref 4004.80, price {px} -> {n} step(s)", trail_steps_done("BUY", 4004.80, px, 0.60) == n))
    r.append(("SELL trail ref 4004.80, price 4004.20 -> 1 step", trail_steps_done("SELL", 4004.80, 4004.20, 0.60) == 1))
    r.append(("Trail target BUY base 4003.95 + 3 x 0.30 = 4004.85", near(trail_target("BUY", 4003.95, 3, 0.30), 4004.85)))
    r.append(("Trail target SELL base 4003.95 - 3 x 0.30 = 4003.05", near(trail_target("SELL", 4003.95, 3, 0.30), 4003.05)))
    for lots, money in [(0.04, 4.0), (0.08, 8.0), (0.10, 10.0)]:
        r.append((f"$1.00 price move on {lots} lots = {money} (tick 0.01 / value 1.00)", near(money_for_move(1.0, lots, 0.01, 1.0), money)))
    r.append(("1% of 5,000 = 50", near(5000 * 1.0 / 100.0, 50.0)))
    up = build_series(73, 4.0, 5, 2.0, 4, 4000.0)
    dn = build_series(73, 2.0, 4, 4.0, 5, 4200.0)
    rg = build_series(73, 3.0, 4, 3.0, 4, 4000.0)
    r.append(("Staircase with higher highs and higher lows = BUY", group_swings(up, 60, 4.0) == 1))
    r.append(("Staircase with lower highs and lower lows = SELL", group_swings(dn, 60, 4.0) == -1))
    r.append(("Equal swings = no trend (WAIT)", group_swings(rg, 60, 4.0) == 0))
    creep = build_series(73, 3.0, 4, 2.95, 4, 4000.0)   # a range whose highs and lows creep up by only 0.20 per cycle
    r.append(("Creeping range falsely reads as a trend with step filter 0 (known weakness of the spec rule)", group_swings(creep, 60, 4.0, 0.0) == 1))
    r.append(("Optional step filter 2.0 removes the false trend", group_swings(creep, 60, 4.0, 2.0) == 0))
    return r


# ------------------------------------------------------------- stage simulator
class Seq:
    """One BUY or SELL sequence on a tick path, following spec sections 8 and 9 (gates assumed to pass)."""

    def __init__(self, t, spread=0.20, trig=1.60, protect=0.25, trail_trig=0.60, trail_step=0.30):
        self.t, self.spread, self.trig, self.protect = t, spread, trig, protect
        self.trail_trig, self.trail_step = trail_trig, trail_step
        self.pos = {}      # stage -> dict(entry, sl, open)
        self.tref = None
        self.tbase = None
        self.steps = 0
        self.log = []

    def px_close(self, bid):
        return bid if self.t == "BUY" else bid + self.spread

    def px_open(self, bid):
        return bid + self.spread if self.t == "BUY" else bid

    def prot(self, st):
        p = self.pos[st]
        return p["sl"] is not None and d(self.t) * (p["sl"] - (p["entry"] + d(self.t) * self.protect)) > -1e-9

    def more(self, a, b):
        return b is None or d(self.t) * (a - b) > 1e-9

    def move(self, st, sl, ev):
        p = self.pos[st]
        if p["open"] and self.more(sl, p["sl"]):
            self.log.append((ev, f"P{st} stop {p['sl']} -> {sl:.2f}"))
            p["sl"] = round(sl, 2)

    def open_stage(self, st, bid, emergency, ev):
        e = round(self.px_open(bid), 2)
        self.pos[st] = {"entry": e, "sl": emergency, "open": True}
        self.log.append((ev, f"P{st} opened at {e:.2f}, emergency stop {emergency:.2f}"))

    def tick(self, bid, emergency=3990.0):
        cp = self.px_close(bid)
        ev = f"bid {bid:.2f}"
        # stops
        for st, p in self.pos.items():
            if p["open"] and p["sl"] is not None and d(self.t) * (cp - p["sl"]) <= 0:
                p["open"] = False
                self.log.append((ev, f"P{st} stopped out at stop {p['sl']:.2f}"))
        if not self.pos:
            self.open_stage(1, bid, emergency, ev)
            return
        fav = lambda st: d(self.t) * (cp - self.pos[st]["entry"])
        for st in sorted(self.pos):
            p = self.pos[st]
            if p["open"] and not self.prot(st) and fav(st) >= self.trig:
                self.move(st, profit_stop_price(self.t, p["entry"], self.protect), ev)
        o = lambda s: s in self.pos and self.pos[s]["open"]
        if o(1) and o(2) and self.prot(2):
            self.move(1, self.pos[2]["sl"], ev)
        if o(3) and self.prot(3):
            for s in (1, 2):
                if o(s):
                    self.move(s, self.pos[3]["sl"], ev)
        if self.tref is None and o(3) and self.prot(3) and all((not o(s)) or d(self.t) * (self.pos[s]["sl"] - self.pos[3]["sl"]) > -1e-9 for s in (1, 2)):
            self.tref, self.tbase = cp, self.pos[3]["sl"]
            self.log.append((ev, f"trailing started: reference {cp:.2f}, shared stop {self.tbase:.2f}"))
        if self.tref is not None:
            n = trail_steps_done(self.t, self.tref, cp, self.trail_trig)
            if n > self.steps:
                tgt = trail_target(self.t, self.tbase, n, self.trail_step)
                for s in (1, 2, 3):
                    if o(s):
                        self.move(s, tgt, ev)
                self.steps = n
                self.log.append((ev, f"trailing step {n} -> stops {tgt:.2f}"))
        # next stages, only from a verified protected state
        if o(1) and self.prot(1) and 2 not in self.pos:
            self.open_stage(2, bid, emergency, ev)
        elif o(1) and o(2) and self.prot(2) and d(self.t) * (self.pos[1]["sl"] - self.pos[2]["sl"]) > -1e-9 and 3 not in self.pos:
            self.open_stage(3, bid, emergency, ev)


def run_path(t, bids, emergency=None, **kw):
    s = Seq(t, **kw)
    em = emergency if emergency is not None else (3990.0 if t == "BUY" else 4010.0)
    for b in bids:
        s.tick(b, emergency=em)
    return s


def frange(a, b, step):
    n = int(round((b - a) / step))
    return [round(a + i * step, 2) for i in range(n + 1)]


def invariants():
    """Random walks: stops never loosen, earlier stops match the newest, never more than three positions."""
    random.seed(11)
    checked = 0
    for _ in range(300):
        t = random.choice(["BUY", "SELL"])
        bid = 4000.0
        s = Seq(t)
        last_sl = {}
        for _ in range(400):
            bid += random.choice([-0.3, -0.1, 0.1, 0.3, 0.6]) * (1 if random.random() < 0.55 else -1) * (1 if t == "BUY" else -1)
            em = 3990.0 if t == "BUY" else 4010.0
            s.tick(round(bid, 2), emergency=em)
            for st, p in s.pos.items():
                if p["open"]:
                    prev = last_sl.get(st)
                    if prev is not None and d(t) * (p["sl"] - prev) < -1e-9:
                        return False, f"stop loosened on P{st}"
                    last_sl[st] = p["sl"]
            if len(s.pos) > 3:
                return False, "more than three positions"
            if 3 in s.pos and s.pos[3]["open"] and s.prot(3):
                for st in (1, 2):
                    if st in s.pos and s.pos[st]["open"] and d(t) * (s.pos[st]["sl"] - s.pos[3]["sl"]) < -1e-9:
                        return False, "earlier stop not matched to the newest"
            checked += 1
    return True, f"{checked} steps checked"


def main():
    ok_all = True
    print("SPEC VECTORS")
    for name, ok in spec_vectors():
        print(f"  [{'PASS' if ok else 'FAIL'}] {name}")
        ok_all &= ok
    ok, msg = invariants()
    print(f"\nSTAGE INVARIANTS on random walks: {'PASS' if ok else 'FAIL'} ({msg})")
    ok_all &= ok

    print("\nEXPECTED TIMELINE, BUY, bid rising 4000.00 -> 4011.00 in 0.10 steps (spread 0.20, gates assumed to pass):")
    s = run_path("BUY", frange(4000.00, 4011.00, 0.10))
    for ev, what in s.log:
        print(f"  {ev:>12}  {what}")
    print("\nSame path as a SELL mirrored (bid falling 4000.00 -> 3989.00):")
    s = run_path("SELL", frange(4000.00, 3989.00, -0.10), emergency=4010.0)
    for ev, what in s.log[:8]:
        print(f"  {ev:>12}  {what}")
    print("\nALL PASS" if ok_all else "\nFAILURES PRESENT")
    return 0 if ok_all else 1


if __name__ == "__main__":
    sys.exit(main())
