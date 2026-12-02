#!/usr/bin/env python3
"""Type-checks an MQL4 EA with g++ -fsyntax-only against a stub header. Evidence of consistency only: MetaEditor is the authority."""
import re, subprocess, sys, tempfile, os

def prep(src):
    s = src
    s = re.sub(r"^\s*#property.*$", "", s, flags=re.M)
    s = s.replace("string &nm[]", "std::vector<string> &nm").replace("double &vl[]", "std::vector<double> &vl")
    s = s.replace("string nA[KMAX], nB[KMAX];", "std::vector<string> nA(KMAX), nB(KMAX);")
    s = s.replace("double vA[KMAX], vB[KMAX];", "std::vector<double> vA(KMAX), vB(KMAX);")
    s = s.replace("string nm[KMAX]; double vl[KMAX];", "std::vector<string> nm(KMAX); std::vector<double> vl(KMAX);")
    s = s.replace("string p[];", "std::vector<string> p;")
    s = s.replace("long cl[];", "std::vector<long> cl;")
    s = re.sub(r"string (\w+)\[\] = \{", r"std::vector<string> \1 = {", s)
    # MQL4 string literals are strings. Make every literal a std::string so '+' and '?:' type-check as in MQL4.
    s = re.sub(r'"(?:[^"\\\n]|\\.)*"', lambda m: 'S_(' + m.group(0) + ')', s)
    return '#include "mql4_shim.h"\ndouble Bid=0, Ask=0, Point=0.01; int Digits=2;\n' + s.replace("extern double Bid", "")

def main(path):
    here = os.path.dirname(os.path.abspath(__file__))
    src = open(path, encoding="utf-8", errors="replace").read()
    out = prep(src)
    with tempfile.NamedTemporaryFile("w", suffix=".cpp", dir=here, delete=False) as f:
        f.write(out)
        tmp = f.name
    try:
        r = subprocess.run(["g++", "-std=c++17", "-fsyntax-only", "-fpermissive", "-w", "-I", here, tmp], capture_output=True, text=True)
        print(r.stderr.replace(tmp, os.path.basename(path)))
        print("RESULT: type check %s" % ("PASSED (still NOT a MetaEditor compile)" if r.returncode == 0 else "FOUND ERRORS"))
        return r.returncode
    finally:
        os.unlink(tmp)

if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
