#!/usr/bin/env python3
"""Performance report for XAUUSD_P_Structure logs (master spec v1.0, section 22).

The bot writes two CSV files in MT4's MQL4\\Files folder:
    P3_<account>_trades.csv   one row per closed position
    P3_<account>_events.csv   every state change, entry, stop move, exit, rejection and error

Usage:
    python3 tools/analyze_p3_log.py P3_123456_trades.csv [P3_123456_events.csv]

It answers the question the spec asks: were losses strategy behaviour, normal
market movement, or execution mistakes?
"""
import csv
import re
import sys
from collections import Counter, defaultdict
from datetime import datetime


def ts(s):
    for fmt in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y.%m.%d"):
        try:
            return datetime.strptime(s.strip(), fmt)
        except ValueError:
            pass
    return None


def f(x):
    try:
        return float(str(x).replace(" ", ""))
    except ValueError:
        return 0.0


def stats(rows, label):
    n = len(rows)
    if n == 0:
        print(f"  {label:<18} no trades")
        return
    nets = [f(r["net"]) for r in rows]
    wins = [x for x in nets if x > 0]
    loss = [x for x in nets if x <= 0]
    gw, gl = sum(wins), -sum(loss)
    pf = gw / gl if gl else float("inf")
    print(f"  {label:<18} trades {n:4d}  net {sum(nets):+9.2f}  win rate {len(wins) / n * 100:5.1f}%  "
          f"avg win {gw / max(len(wins), 1):7.2f}  avg loss {gl / max(len(loss), 1):7.2f}  PF {pf:5.2f}")


def max_drawdown(nets):
    peak = cum = dd = 0.0
    for x in nets:
        cum += x
        peak = max(peak, cum)
        dd = max(dd, peak - cum)
    return dd


def session_of(dt):
    h = dt.hour
    if 2 <= h < 10:
        return "Asia 02-10"
    if 10 <= h < 15:
        return "London 10-15"
    if 15 <= h < 19:
        return "Overlap 15-19"
    return "Late NY 19-02"


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    with open(argv[1], newline="", encoding="utf-8", errors="replace") as fh:
        rows = [r for r in csv.DictReader(fh) if r.get("net") not in (None, "")]
    rows.sort(key=lambda r: ts(r["close_time"]) or datetime.min)
    print(f"\nTRADES FILE: {argv[1]}   positions: {len(rows)}")
    if not rows:
        print("  nothing to analyse yet")
    else:
        nets = [f(r["net"]) for r in rows]
        wins = [x for x in nets if x > 0]
        loss = [x for x in nets if x <= 0]
        n = len(rows)
        avg_w = sum(wins) / max(len(wins), 1)
        avg_l = -sum(loss) / max(len(loss), 1)
        wr = len(wins) / n
        print("\nOVERALL")
        print(f"  net P/L                {sum(nets):+.2f}")
        print(f"  win rate               {wr * 100:.1f}%")
        print(f"  average win / loss     {avg_w:.2f} / {avg_l:.2f}   risk/reward {avg_w / avg_l if avg_l else float('inf'):.2f}")
        print(f"  expectancy per trade   {wr * avg_w - (1 - wr) * avg_l:+.2f}")
        gl = -sum(loss)
        print(f"  profit factor          {sum(wins) / gl if gl else float('inf'):.2f}")
        print(f"  maximum drawdown       {max_drawdown(nets):.2f}")
        streak = best = 0
        for x in nets:
            streak = streak + 1 if x <= 0 else 0
            best = max(best, streak)
        print(f"  longest losing streak  {best}")
        hold = [(ts(r["close_time"]) - ts(r["open_time"])).total_seconds() / 60 for r in rows if ts(r["close_time"]) and ts(r["open_time"])]
        if hold:
            print(f"  average holding time   {sum(hold) / len(hold):.1f} minutes")
        slip = [f(r["slippage"]) for r in rows]
        spr = [f(r["spread_entry"]) for r in rows]
        print(f"  entry slippage (price) avg {sum(slip) / n:+.3f}, worst {max(slip):+.3f}; spread at entry avg {sum(spr) / n:.2f}")

        print("\nBY DIRECTION")
        for k in ("BUY", "SELL"):
            stats([r for r in rows if r["dir"] == k], k)
        print("\nBY POSITION (stage)")
        for k in ("1", "2", "3"):
            stats([r for r in rows if r["stage"] == k], f"Position {k}")
        print("\nBY MODE (SIM = paper, TEST = tester, DEMO = demo orders)")
        for k in sorted({r["mode"] for r in rows}):
            stats([r for r in rows if r["mode"] == k], k)
        print("\nBY SESSION (broker server time of the entry)")
        by = defaultdict(list)
        for r in rows:
            t = ts(r["open_time"])
            if t:
                by[session_of(t)].append(r)
        for k in sorted(by):
            stats(by[k], k)
        print("\nNORMAL vs NEWSDAY: this build runs normal mode only (Newsday disabled).")

        print("\nLOSS ATTRIBUTION (strategy behaviour vs execution)")
        reasons = defaultdict(list)
        for r in rows:
            reasons[r["exit_reason"]].append(f(r["net"]))
        for k, v in sorted(reasons.items(), key=lambda kv: sum(kv[1])):
            print(f"  {k:<42} trades {len(v):4d}  net {sum(v):+9.2f}")
        print("  Reading it: 'emergency stop' = the strategy's structural stop did its job (normal losses).")
        print("  'profit stop' = the staged protection worked. 'other (manual or broker action)' deserves a look.")

        over = [r for r in rows if f(r["net"]) < 0 and -f(r["net"]) > f(r["risk_at_entry"]) * 1.05 and f(r["risk_at_entry"]) > 0]
        print(f"\nRISK-LIMIT CHECK: {len(over)} position(s) lost more than 105% of the planned risk recorded at entry")
        for r in over[:10]:
            print(f"    {r['close_time']}  stage {r['stage']}  net {r['net']}  planned {r['risk_at_entry']}  ({r['exit_reason']})")

        seqs = defaultdict(list)
        for r in rows:
            seqs[r["sid"]].append(r)
        reach = Counter(len({x["stage"] for x in v}) for v in seqs.values())
        print(f"\nSEQUENCES: {len(seqs)}   reached 1 / 2 / 3 positions: {reach.get(1, 0)} / {reach.get(2, 0)} / {reach.get(3, 0)}")
        snets = [sum(f(x["net"]) for x in v) for v in seqs.values()]
        sw = [x for x in snets if x > 0]
        print(f"  sequences in profit: {len(sw)} of {len(snets)}   net per sequence avg {sum(snets) / max(len(snets), 1):+.2f}")

    if len(argv) > 2:
        with open(argv[2], newline="", encoding="utf-8", errors="replace") as fh:
            ev = list(csv.DictReader(fh))
        print(f"\nEVENTS FILE: {argv[2]}   events: {len(ev)}")
        kinds = Counter(e["kind"] for e in ev)
        for k, v in kinds.most_common():
            print(f"  {k:<12} {v}")
        errs = [e for e in ev if e["kind"] == "EXEC_ERROR"]
        print(f"\nEXECUTION ERRORS: {len(errs)}")
        for e in errs[:10]:
            print(f"    {e['time']}  {e['note']}")
        rej = Counter(re.sub(r"\d+(\.\d+)?", "#", e["note"])[:110] for e in ev if e["kind"] == "REJECT")
        print("\nREJECTED ENTRIES AND ACTIONS (numbers masked)")
        for k, v in rej.most_common(15):
            print(f"  {v:5d}  {k}")
        moves = [e for e in ev if e["kind"] == "STOP_MOVE"]
        bad = [e for e in moves if "NOT confirmed" in e["note"]]
        print(f"\nSTOP MOVES: {len(moves)}   not confirmed: {len(bad)}")
        states = Counter(e["note"].split(" -> ")[-1] for e in ev if e["kind"] == "STATE" and " -> " in e["note"])
        print("\nTIME-IN-STATE ENTRIES (how often each state was entered)")
        for k, v in states.most_common():
            print(f"  {v:5d}  {k}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
