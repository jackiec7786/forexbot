#!/usr/bin/env python3
"""Tiny static checker for MQL4 sources. It is NOT a compiler and cannot prove a file compiles.

It catches the mistakes that are cheap to find without MetaEditor:
  * unbalanced (), {}, []
  * a user function called before it is defined or forward-declared (MQL4 requires this)
  * duplicate function definitions
  * wrong number of arguments to a user function (default parameters respected)
  * calls to functions that are neither user-defined nor on the built-in list (printed for manual review)

Usage:  python3 tools/mq4_lint.py mt4/XAUUSD_P_Structure_v3.mq4
Exit code 1 when a hard problem is found.
"""
import re
import sys

BUILTIN = set("""
Alert Print Comment SendNotification MathAbs MathMax MathMin MathFloor MathCeil MathRound MathPow MathSqrt
StringLen StringSubstr StringFind StringReplace StringSplit StringGetChar StringToDouble StringToInteger StringToUpper StringToLower
DoubleToString IntegerToString TimeToString NormalizeDouble
OrderSend OrderModify OrderClose OrderDelete OrderSelect OrdersTotal OrdersHistoryTotal OrderType OrderLots OrderOpenPrice OrderStopLoss
OrderTakeProfit OrderClosePrice OrderProfit OrderCommission OrderSwap OrderOpenTime OrderCloseTime OrderComment OrderSymbol OrderMagicNumber OrderTicket
MarketInfo RefreshRates Symbol AccountNumber AccountBalance AccountEquity AccountFreeMargin AccountFreeMarginCheck AccountMargin AccountCurrency
AccountLeverage AccountStopoutMode AccountStopoutLevel IsDemo IsTesting IsVisualMode IsTradeAllowed IsTradeContextBusy IsConnected
TimeCurrent TimeLocal TimeGMT GetTickCount GetLastError ResetLastError
iTime iClose iATR iBars iBarShift PeriodSeconds
FileOpen FileClose FileWrite FileWriteString FileReadString FileIsEnding FileIsExist FileDelete FileFlush FileSeek FileSize
GlobalVariableCheck GlobalVariableGet GlobalVariableSet GlobalVariableSetOnCondition GlobalVariableDel
EventSetTimer EventKillTimer ChartID ChartFirst ChartNext ArraySize ArrayResize
if for while switch return sizeof
""".split())
TYPES = r"(?:void|bool|int|long|double|string|datetime|uint|color)"


def strip(src):
    out = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            while i < n and src[i] != "\n":
                i += 1
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
        elif c == '"':
            out.append('""')
            i += 1
            while i < n and src[i] != '"':
                i += 2 if src[i] == "\\" else 1
            i += 1
        elif c == "'":
            out.append("'x'")
            i += 1
            while i < n and src[i] != "'":
                i += 2 if src[i] == "\\" else 1
            i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def split_args(s):
    depth, cur, args = 0, "", []
    for ch in s:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        if ch == "," and depth == 0:
            args.append(cur)
            cur = ""
        else:
            cur += ch
    if cur.strip() or args:
        args.append(cur)
    return [a for a in args if a.strip() != ""] if s.strip() else []


def main(path):
    raw = open(path, encoding="utf-8", errors="replace").read()
    src = strip(raw)
    problems, notes = [], []

    for a, b in ("()", "{}", "[]"):
        if src.count(a) != src.count(b):
            problems.append("unbalanced %s%s: %d vs %d" % (a, b, src.count(a), src.count(b)))

    # top level function headers
    funcs = {}      # name -> list of (pos, nparams, nmin, is_def)
    pat = re.compile(r"^[ \t]*(?:%s)[ \t]+(\w+)[ \t]*\(([^;{}]*)\)[ \t]*(;|\{|\n[ \t]*\{)" % TYPES, re.M)
    depth_at = []
    d = 0
    for i, ch in enumerate(src):
        depth_at.append(d)
        if ch == "{":
            d += 1
        elif ch == "}":
            d -= 1
    for m in pat.finditer(src):
        if depth_at[m.start()] != 0:
            continue
        name, params, tail = m.group(1), m.group(2), m.group(3)
        plist = split_args(params)
        nmin = len([p for p in plist if "=" not in p])
        funcs.setdefault(name, []).append((m.start(), len(plist), nmin, tail.strip() != ";"))
    for name, defs in funcs.items():
        if sum(1 for x in defs if x[3]) > 1:
            problems.append("function %s is defined more than once" % name)

    # calls
    call = re.compile(r"\b(\w+)\s*\(")
    unknown = {}
    for m in call.finditer(src):
        name = m.group(1)
        pos = m.start()
        if name in BUILTIN:
            continue
        # skip the headers themselves
        hdr_positions = [x[0] for x in funcs.get(name, [])]
        line_start = src.rfind("\n", 0, pos) + 1
        prefix = src[line_start:pos]
        if re.match(r"^\s*(?:%s)\s+$" % TYPES, prefix):
            continue
        if name in funcs:
            first_decl = min(x[0] for x in funcs[name])
            if pos < first_decl:
                line = src.count("\n", 0, pos) + 1
                problems.append("line %d: %s() is called before it is declared" % (line, name))
            # arg count
            j, depth = m.end(), 1
            while j < len(src) and depth:
                depth += (src[j] == "(") - (src[j] == ")")
                j += 1
            args = split_args(src[m.end():j - 1])
            ok = any(nmin <= len(args) <= npar for _, npar, nmin, _ in funcs[name])
            if not ok:
                line = src.count("\n", 0, pos) + 1
                problems.append("line %d: %s() called with %d args, expected %s" % (
                    line, name, len(args), "/".join("%d-%d" % (x[2], x[1]) for x in funcs[name])))
        else:
            if re.match(r"^[A-Z]{2,}", name) and name not in ("PT",):
                pass
            unknown.setdefault(name, src.count("\n", 0, pos) + 1)

    print("%s: %d lines, %d user functions" % (path, raw.count("\n") + 1, len(funcs)))
    # calls that are probably MQL4 built-ins or constants used like functions: show for review
    if unknown:
        notes.append("calls to names that are not user functions (verify each is an MQL4 built-in): " + ", ".join(
            "%s(line %d)" % (k, v) for k, v in sorted(unknown.items())))
    for p in problems:
        print("PROBLEM:", p)
    for n in notes:
        print("REVIEW :", n)
    print("RESULT : %s" % ("hard problems found" if problems else "no hard problems found (this is NOT a compile)"))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]) if len(sys.argv) > 1 else 2)
