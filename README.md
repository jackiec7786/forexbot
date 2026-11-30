# forexbot

An MT4 Expert Advisor for **P's XAU/USD three-position method**. The method belongs to its owner. The default settings follow the owner's rules exactly. A risk-limited alternative is built in as a switch, so both can be compared on the same data.

**Nothing here is proven to make money.** Backtest first, then demo, before any real money.

The full rules register (each rule, its source and when it changed) is in [`docs/METHOD_v1.1.md`](docs/METHOD_v1.1.md).

## What's here

| Path | What it is |
|---|---|
| `mt4/XAUUSD_P_Structure.mq4` | **v2.00 (Nov 30): the complete master spec v1.0.** Starts trade-disabled (paper positions), 16-state machine, structural stops, 1% sequence risk, saved state, CSV audit logs, demo only, magic 777001. Notes, install steps and the verification checklist: `docs/P_STRUCTURE_BOT.md`. |
| `tests/p3_reference_model.py`, `tools/analyze_p3_log.py` | Python reference tests for the structure bot's rules, and the report tool for its CSV logs. |
| `mt4/P_ThreePosition.mq4` | **P's method rebuilt from the original handoff only** (Nov 10). No added exit rules. See below. |
| `mt4/XAUUSD_TrendScaler_v2.mq4` | **Current bot (Nov 18).** The v1.30 bot with no starting stop on Positions 2/3 (`LaterStopDollars = 0`), daily limits off, New York entry block on. Same magic number as v1: remove v1 from the chart first. |
| `mt4/XAUUSD_TrendScaler.mq4` | v1.30, kept for comparison. Differs from v2 only in `LaterStopDollars = 1.50`. |
| `server/`, `tradingview/`, `deploy/` | **Parked.** An earlier TradingView signal server with a news filter. The current EA doesn't use it. |

## P_ThreePosition: P's original method (Nov 10 rebuild)

Built from the Oct 18 handoff only, with the numbers the user chose: $3 steps, $0.50 stop buffer, and $0.30 trailing every $0.90 once all three are in. BUY example (SELL is the mirror image):

1. Trend up (price above its level 30 min and 2 h ago): open **Position 1, 0.04 lots, no stop**.
2. Position 1 **+$3**: its stop goes to entry + $0.50. Once MT4 accepts it, open **Position 2, 0.08**.
3. Position 2 **+$3**: both stops go to Position 2's entry + $0.50. Once accepted, open **Position 3, 0.10**.
4. Position 3 **+$3**: all stops go to Position 3's entry + $0.50, then **+$0.30 for every further $0.90**.
5. **+25%** of the day's starting balance: close everything, done for the day.

Stops are never negative and never move backward. It never adds to a losing position and never opens a fourth.

**Protections, added by the user on Nov 10.** They're on by default, and each has an off switch:

| Setting | Default | What it does | Off = P's rule |
|---|---|---|---|
| `Position1StopDollars` | 10 | Position 1 opens with a stop $10 against it (about -$40 at 0.04 lots) until its profit stop replaces it | 0 |
| `CloseLeftover` | true | If Position 1 is gone and a later position has no profit stop yet, close it | false |
| `DailyLossLimitPercent` | 3 | At -3% for the day, close everything and stop until tomorrow | 0 |

With all three off, the bot is P's method exactly as written: a losing position is held until it recovers or the broker's margin stop-out closes it. The trend-turn exit is not included.

It uses magic number **444444**, so it never touches trades from `XAUUSD_TrendScaler` (333333).

## The method, as coded (XAUUSD_TrendScaler)

**Trend.** The EA checks closed 5-minute bars:
- price above its level 30 minutes ago **and** above its level 2 hours ago: BUY
- below both: SELL
- anything else (sideways or mixed): WAIT

**Position 1.** Opens in the trend direction at **0.04 lots** (always the smallest), with a **$10 stop against it** (`Position1StopDollars`, added Nov 6 by the user; set 0 for P's original no-stop rule). The profit stop below replaces it once Position 1 is $3 in profit.

**Stop, then Position 2.** When price has moved $3 in your favour and Position 1 is in profit:
1. Position 1's stop goes to $0.50 past its entry, locking a small profit.
2. **Only once that stop is accepted** does Position 2 open, at **0.08 lots**.

**Stops, then Position 3.** As soon as price is $0.50 past Position 2's open, both stops move there: above it for a BUY, below it for a SELL. Once both are protected and price has moved another $3, Position 3 opens at **0.10 lots**.

**All three in.** All stops move $0.50 past Position 3's open, then every further $3 move lifts all stops by $3. That's the same `StepDollars` setting, so adding and stepping stay in sync. MT4 can't accept a profit stop on the newest position until price is past its entry, so $0.50 past is the earliest point.

**Positions 2 and 3 start with a small stop** (`LaterStopDollars = 1.50`, added Nov 10). It sits $1.50 against their entry until the profit stops replace it. Before this, a Position 2 opened just before gold turned had no stop. It drifted down until Position 1's stop hit, and was then closed at about −$23 (16 times, −$369, between Nov 6 and Nov 10). Now it stops at about −$14 and Position 1 stays open. After a Position 2 or 3 closes at a loss, the bot waits `AddCooldownMinutes = 5` before adding again, so it doesn't re-buy at the same failing level.

**v1.30 (Nov 11), all switchable:**
- `StopoutCooldownMinutes = 15`: after Position 1 hits its loss stop, no new Position 1 for 15 minutes. Losing stop-outs come in clusters; replaying the 148 stacks from Nov 6–10, a 15-minute pause would have skipped 19 stacks worth −$238 (in-sample, so expect less).
- `ChopATRMult = 0` (off): skip entries when the 2-hour move is under this × ATR(14). Untested; try 0.5 in the Strategy Tester.
- `ReversalConfirmBars = 1` (previous behaviour): require the trend exit to hold for this many closed bars before closing.
- `PostBurstCooldownMinutes = 0` (off): pause after a stack closes with at least `PostBurstDollars` profit.

**Trend turns against you.** If the trend reading turns the other way (by default the same 30 min / 2 h reading as the entry), the EA closes every position that doesn't yet have a profit stop. In sideways markets this flip-flops (whipsaw). Setting `ExitShortMinutes = 120` and `ExitLongMinutes = 180` makes the exit slower, which is an option you can test. This can mean taking a loss. Positions already locked in profit keep their stops. Switch it off with `ExitOnTrendReversal = false`.

**A stop is hit while another position is unprotected.** For example, Position 1 closes at its profit stop while Position 2 has no profit stop yet. The move has failed, so the EA closes the leftover too, usually a small net loss. This is checked on every price tick, so a failed close or a restart can't leave a position stranded. No position is ever left behind without a stop. Earlier stops also aren't pulled up when a new position opens, so a small dip doesn't knock out Position 1 early.

**Current defaults (Nov 18): P's original method plus the fixes, no daily limits.** Kept: the $10 Position 1 stop, the $1.50 Position 2/3 starting stop, the 5-minute add pause, the leftover close, the trend exit, the 15-minute pause after a Position 1 stop-out, and the late New York block. Off: the +$400 / +$500 exit, the day lock and the daily loss limit. P's own percent targets (+10% no new trades, +25% close all) are unchanged.

**No new trades in late New York (Nov 17).** Between **19:00 and 02:00 server time** (`NoEntryStartHour`, `NoEntryEndHour`), the bot opens no new Position 1. Open trades are still managed and a running stack can still add. On the Nov 6–10 demo trades these hours lost $146 (profit factor 0.74), while London (10:00–15:00) and the London + New York overlap (15:00–19:00) made $616. That's three days of data, in-sample. Hours are broker server time (top of Market Watch); set both to the same number to switch it off.

**Day lock (Nov 17; OFF since Nov 18).** Optional.  Once the day's banked (closed-trade) profit has reached **$100** (`DayLockArmDollars`), the bot stops for the day if the day's result, open trades included, falls back to **50%** of the best banked profit (`DayLockKeepPercent`). Example: best banked +$200 → the day stops at +$100. Replayed on the Nov 4–10 demo trades it turned 2 of 3 red days green and didn't cut the +$385 day, though on that day it came within about $6 of stopping at around +$107. It can't make a day green that never reaches +$100. Set `DayLockArmDollars = 0` to switch it off.

**Daily loss limit (Nov 17; OFF since Nov 18, `DailyLossLimitPercent = 0`).** Optional. Example if switched on at 5%: if the day is down 5% of its starting balance (about −$250 on $5,000, open trades included), everything closes and the bot stops until the next broker day. 3% was tried in a replay and was too tight: this bot's days often dip −$150 to −$216 before recovering. Set 0 to switch it off.

**General failsafe (optional, off by default).** `SafetyStopDollars` puts a stop that far against you on every position, including ones already open. It replaces the Position 1 and Position 2/3 stops with one distance for all. Profit stops still take over once a trade is in profit.

**Rules that never change:**
- stops only move in your favour and are always in profit
- never add to a losing position
- three positions at most

**Daily exit in dollars (Nov 17; OFF since Nov 18, both set to 0).** Optional. Example if switched on: At **+$400** for the day (`DailyGoalDollars`), no new Position 1 opens; open trades keep running on their profit stops. At **+$500** (`DailyProfitStopDollars`), everything closes and the bot stops until the next broker day. Both count open trades (equity) against the day's starting balance. Set either to 0 to switch it off.

**Session (per broker day), percent version:**
- at +10% equity, no new Position 1 (open trades keep running)
- at +25%, close everything and stop for the day

### Test assumptions (agreed, not proven)

| Setting | Value | Owner's wording |
|---|---|---|
| `TrendShortMinutes` / `TrendLongMinutes` | 30 / 120 (also test 180) | "observe 15–30 min, review 30 min to 2 h", "the prior two to three hours" |
| `ExitShortMinutes` / `ExitLongMinutes` | 30 / 120 (same as entry; 120 / 180 is a slower option) | not in P's rules |
| `StepDollars` | $3 | "several dollars"; P's $1.75 (Nov 5) tested and reverted Nov 6 |
| `BufferDollars` | $0.50 | "slightly"; P's $0.25 (Nov 5) tested and reverted Nov 6 |
| Sizes | fixed 0.04 / 0.08 / 0.10 lots | "my first position should always be my lowest amount, say 0.04" |
| Session | resets each broker day; +10% only blocks new entries | the 10% vs 25% behaviour is undefined |

These are all inputs, so you can change them without editing code.

### Not built yet

- **Newsday mode** (0.10 / 0.10 / 0.10, +50% target). Its rules are still undefined.

## The risk you need to see before testing

The numbers below assume gold at $4,000, 100 oz per lot, and a broker that closes positions when margin level falls to 50%. Check your broker's real values.

| Leverage | Margin for Position 1 (0.04) | Margin for all three (0.22) | Balance to hold all three at 200% margin level |
|---|---|---|---|
| 1:50 | $320 | $1,760 | about $3,500 |
| 1:100 | $160 | $880 | about $1,760 |
| 1:500 | $32 | $176 | about $350 |

If margin is short, the EA skips the position and logs why. It never shrinks the sizes to make them fit.

**Position 1 has no losing stop.** At 0.04 lots, every $1 gold moves against it costs $4. At 1:50, the broker's stop-out comes after roughly:
- a **$85 move** against you on a $500 account
- **$210** on $1,000
- **$1,210** on $5,000

Gold can move $50 or more in a day.

That's why the alternative exists. The backtest should show which version survives.

## Step 1: Backtest both versions

1. Copy `mt4/XAUUSD_TrendScaler.mq4` into MT4's `MQL4/Experts` folder (File → Open Data Folder) and compile it in MetaEditor.
2. Strategy Tester: XAUUSD, model **Every tick**, **at least 2 years**, the same dates for both runs.
   - **Run A (owner's method):** default inputs.
   - **Run B (risk-limited):** `SizingMode = RISK_PERCENT`, `SafetyStopDollars = 10`, `RiskPercentPerStack = 1`, `DailyLossLimitPercent = 3`.
3. Set the tester's deposit and leverage to what you'd really use (1:50 is P's tutorial setting; see the table above for the balance it needs).
4. Compare:
   - **Number of trades:** 100 or more before the result means anything.
   - **Profit factor:** below 1.2 means no real edge after costs.
   - **Max drawdown,** and whether the account ever hit a margin stop-out.
   - **Out-of-sample check:** tune on 2023–2024 only, then run 2025 unchanged.
5. If both fail, stop. Change the idea, not the code.

## If the bot isn't trading

The top-left corner of the chart shows a status panel with AutoTrading, trend, spread, today's result, and a **Status** line that says what the bot is waiting for. Common causes:

| Status / symptom | Fix |
|---|---|
| No panel at all | The EA isn't running. Check the Experts tab for a load or compile error, and that the EA is attached to an XAUUSD chart. |
| "Trading is OFF" | Turn on the **AutoTrading** button in the toolbar and tick **Allow live trading** in the EA's settings (Common tab). The face in the chart corner should smile. |
| "No price updates…" | The market is closed (gold stops Friday night to Sunday night, plus holidays) or MT4 is disconnected (check the bottom-right corner). |
| "No clear trend" | Normal. The bot only trades when 30 min and 2 h agree. |
| "Spread … above MaxSpreadDollars" | The broker's spread is wider than $0.60. Wait, or raise `MaxSpreadDollars` a little. |
| "not enough margin" | Leverage is too low for the formula (see the table above). |
| "rejected by the broker. Error N" | Look up the error number in the Experts tab and send it to us. |

## Step 2: Demo account for at least 1 month

Attach the EA to an XAUUSD chart on a **demo** account with the version that passed. Check that it trades the way the backtest did.

### Track it with Myfxbook

Myfxbook is only for tracking. It never affects trades.

1. Create a free account at myfxbook.com.
2. Go to **Portfolio → Add account → MetaTrader 4** and choose the **auto-update** option. You'll need your broker's server name, your account number and your **investor password**. Nothing gets installed in MT4.
3. Keep the account **private** until the results are worth showing.

Rules:
- **Only use the investor (read-only) password.** Never give any website your main trading password. Your broker can show or reset the investor password.
- **Give the bot its own account.** Manual trades or other bots on the same account get mixed into the stats.

After a month, compare against the backtest:

| Metric | What to look for |
|---|---|
| Max drawdown | Close to the backtest. Much worse means the backtest was too optimistic. |
| Profit factor and number of trades | Roughly in line with the backtest. |
| Biggest loss | Run A: how close it came to a stop-out. Run B: capped near the $10 safety stop. |

## Parked: signal server

`server/` holds a FastAPI server. It takes TradingView alerts, ignores signals older than 15 minutes and blocks trading 30 minutes around high-impact USD news. It's tested (`cd server && pytest`) but **not connected to the current EA**: the method reads the trend in MT4 itself. `deploy/` has its systemd and Caddy files. The news filter could come back later as an optional check if a backtest shows it helps.
