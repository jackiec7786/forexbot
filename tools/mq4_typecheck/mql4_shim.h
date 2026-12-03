// Stub declarations of the MT4 API, used ONLY to type-check the EA source with g++ -fsyntax-only.
// This is not a compiler for MQL4: MetaEditor remains the authority.
#pragma once
#include <string>
#include <vector>
#include <cmath>
#include <cstdint>
#include <cstddef>
typedef std::string string;
inline std::string S_(const char* s) { return std::string(s); }
typedef long datetime;
typedef unsigned int uint;
typedef unsigned short ushort;
typedef int color;
typedef int ENUM_TIMEFRAMES;
#define input
#define clrBlue 1
#define clrRed 2
#define clrGreen 3
#define clrWhite 4
enum { PERIOD_M15 = 15, PERIOD_H1 = 60, PERIOD_D1 = 1440 };
enum { OP_BUY = 0, OP_SELL = 1 };
enum { SELECT_BY_POS = 1, SELECT_BY_TICKET = 0, MODE_TRADES = 0, MODE_HISTORY = 1 };
enum { MODE_POINT = 11, MODE_TICKSIZE = 26, MODE_TICKVALUE = 27, MODE_LOTSIZE = 15, MODE_MINLOT = 23, MODE_LOTSTEP = 24, MODE_MAXLOT = 25,
       MODE_STOPLEVEL = 14, MODE_FREEZELEVEL = 33, MODE_MARGINREQUIRED = 32, MODE_TRADEALLOWED = 22, MODE_TIME = 5 };
enum { FILE_READ = 1, FILE_WRITE = 2, FILE_CSV = 4, FILE_TXT = 8, FILE_ANSI = 16, FILE_SHARE_READ = 32, FILE_SHARE_WRITE = 64 };
#undef SEEK_END
enum { SEEK_END = 2, INVALID_HANDLE = -1, TIME_DATE = 1, TIME_MINUTES = 2, TIME_SECONDS = 4 };
enum { INIT_SUCCEEDED = 0, INIT_FAILED = 1, INIT_PARAMETERS_INCORRECT = 2 };

extern double Bid, Ask, Point;
extern int Digits;

template<class... A> void Print(A... a) {}
template<class... A> void Alert(A... a) {}
template<class... A> void Comment(A... a) {}
template<class... A> int FileWrite(int h, A... a) { return 0; }
bool SendNotification(string s);
inline double MathAbs(double x) { return std::fabs(x); }
inline double MathMax(double a, double b) { return a > b ? a : b; }
inline double MathMin(double a, double b) { return a < b ? a : b; }
inline double MathFloor(double x) { return std::floor(x); }
inline double MathCeil(double x) { return std::ceil(x); }
inline double MathRound(double x) { return std::round(x); }
int StringLen(string s);
string StringSubstr(string s, int start, int len = -1);
int StringFind(string s, string f, int start = 0);
int StringReplace(string &s, string f, string r);
int StringSplit(string s, ushort sep, std::vector<string> &out);
int StringGetChar(string s, int pos);
void StringToUpper(string &s);
double StringToDouble(string s);
long StringToInteger(string s);
string DoubleToString(double v, int digits = 8);
string IntegerToString(long v, int len = 0, ushort fill = ' ');
string TimeToString(datetime t, int mode = 3);
double NormalizeDouble(double v, int d);
template<class T, size_t N> int ArraySize(T (&)[N]) { return (int)N; }
template<class T> int ArraySize(std::vector<T> &v) { return (int)v.size(); }
template<class T> int ArrayResize(std::vector<T> &v, int n) { v.resize(n); return n; }
int OrderSend(string sym, int type, double lots, double price, int slip, double sl, double tp, string cm, int magic, datetime exp, color c);
bool OrderModify(int t, double p, double sl, double tp, datetime e, color c);
bool OrderClose(int t, double lots, double price, int slip, color c);
bool OrderDelete(int t);
bool OrderSelect(int idx, int sel, int pool = 0);
int OrdersTotal(); int OrdersHistoryTotal();
int OrderType(); double OrderLots(); double OrderOpenPrice(); double OrderStopLoss(); double OrderTakeProfit(); double OrderClosePrice();
double OrderProfit(); double OrderCommission(); double OrderSwap(); datetime OrderOpenTime(); datetime OrderCloseTime();
string OrderComment(); string OrderSymbol(); int OrderMagicNumber(); int OrderTicket();
double MarketInfo(string s, int m); bool RefreshRates(); string Symbol();
int AccountNumber(); double AccountBalance(); double AccountEquity(); double AccountFreeMargin(); double AccountFreeMarginCheck(string s, int t, double l);
double AccountMargin(); string AccountCurrency(); int AccountLeverage(); int AccountStopoutMode(); int AccountStopoutLevel();
bool IsDemo(); bool IsTesting(); bool IsVisualMode(); bool IsTradeAllowed(); bool IsTradeContextBusy(); bool IsConnected();
datetime TimeCurrent(); datetime TimeLocal(); datetime TimeGMT(); uint GetTickCount(); int GetLastError(); void ResetLastError();
datetime iTime(string s, int tf, int shift); double iClose(string s, int tf, int shift); double iATR(string s, int tf, int per, int shift);
int iBars(string s, int tf); int iBarShift(string s, int tf, datetime t, bool exact = false); int PeriodSeconds(int tf = 0);
int FileOpen(string n, int flags, ushort delim = 0); void FileClose(int h); uint FileWriteString(int h, string s); string FileReadString(int h);
bool FileIsEnding(int h); bool FileIsExist(string n, int c = 0); bool FileDelete(string n); void FileFlush(int h); bool FileSeek(int h, long off, int origin);
ulong FileSize(int h);
bool GlobalVariableCheck(string n); double GlobalVariableGet(string n); datetime GlobalVariableSet(string n, double v);
bool GlobalVariableSetOnCondition(string n, double v, double c); bool GlobalVariableDel(string n);
bool EventSetTimer(int s); void EventKillTimer();
long ChartID(); long ChartFirst(); long ChartNext(long c);
