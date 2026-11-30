# XAUUSD_P_Structure v2.00: build notes (master spec v1.0, complete)

File: `mt4/XAUUSD_P_Structure.mq4`. **Demo only.** It starts **trade-disabled** (`SimulationMode = true`): no order is ever sent, positions are paper positions. Its own magic number is **777001**. The existing bots (`XAUUSD_TrendScaler` 333333, `P_ThreePosition` 444444) and the parked Python server are **not touched**.

## 0. Status

| Item | State |
|---|---|
| Source written | Yes. One file, about 1,500 lines |
| **Compiled in MetaEditor** | **No.** MetaEditor isn't available where this was written. Compile it first |
| Static checks | Passed: brackets balance, no undefined or duplicate functions, no argument-count errors, no clashes with MT4 built-in names, full line-by-line read-through |
| Rule arithmetic | Python reference model (`tests/p3_reference_model.py`) passes every numeric example in the spec and 120,000 random stage steps. The bot repeats the same vectors as its own **SELFTEST** on start (Journal: `SELFTEST PASS`) and refuses to start if one fails |
| Strategy Tester run | **No** |
| Deployed on the VPS | **No** |

## 1. My understanding of the strategy

- **Gold only, MT4.** Trend-following on closed prices: M15 and H1 swings must both show higher highs and higher lows (BUY) or lower highs and lower lows (SELL). Anything else is WAIT.
- **Three positions, fixed lots** 0.04 / 0.08 / 0.10, never scaled, never shrunk. A stage that doesn't fit is rejected.
- **Every position opens with its own structural emergency stop:** newest swing low (BUY) or high (SELL) ∓ 0.4 × ATR(14), at most 2 × ATR from entry. If the broker refuses the order with a stop, no order is sent.
- **1% of the balance at the start of the whole sequence** is the maximum planned risk. It is checked before each stage.
- **Stages:** +$1.60 of price movement from the actual fill → stop at fill +$0.25 → next position. Position 2's profit stop moves Position 1's stop to the same price. Position 3's moves both. Stops never loosen.
- **After stage three:** +$0.30 on every surviving stop for each further $0.60. No fourth position, no averaging down, no reversal.
- **Session** (broker day): 10% milestone (recorded), 20% ceiling (close all, halt), 5% loss cutoff (close all, halt). Newsday is disabled.
- **All distances are XAU/USD price movement,** not account dollars. Money always comes from the broker's tick size and tick value.

## 2. Ambiguities that could cause a wrong order or stop modification

| # | Ambiguity | What the bot does | If this is wrong |
|---|---|---|---|
| 1 | Does the 2 × ATR limit apply to the swing or to the final stop? | The **final stop** (swing plus buffer) | Entries are rejected more often than you intend |
| 2 | "Displacement": measured from what? | From the **previous accepted swing**. The first swing is an anchor | Different swings are accepted |
| 3 | Which swing sets Positions 2 and 3's emergency stop? | The **newest accepted** swing at the time of each entry | Position 2's stop can sit farther than Position 1's |
| 4 | Any trailing before stage three? | **None.** Position 1 and 2 stay at +$0.25 until stage three completes | Winners are capped near $1–$4 whenever Position 3 doesn't open |
| 5 | What if Position 1's stop is hit while Position 2 is open? | Position 2 keeps its structural stop. `CloseLeftoverWhenP1Gone` (not in the spec) is off | A failed Position 2 can lose up to its structural stop (bounded by the 1% gate) |
| 6 | The $0.25 stop can't be placed at the trigger (broker minimum distance) | **WAIT.** Retries as price moves. Never opens the next stage. Logs a warning at start-up if this will happen | None: no number changes |
| 7 | Session baseline if the bot is attached mid-session | The balance and equity **at attach time** | Session percentages are measured from a later point |
| 8 | "Fresh confirmed trend" for a new sequence | A **new M15 bar** with both timeframes agreeing | Re-entry on the same structure |
| 9 | Retry frequency | Position 1: once per M15 bar. Positions 2 and 3: every 10 seconds | None |
| 10 | Spread limit | **$0.60** (not in the spec, a research setting) | Fewer or more entries |
| 11 | Unresolved order request | Saved before the order is sent. If no confirmation arrives, entries stop. The order is adopted if found at the broker, or released after 180 seconds | None |
| 12 | The execution-error procedure | **Proposed, needs your approval:** suspend entries, try once to re-attach the recorded stop, else close at market, notify | A procedure you didn't approve closes a position |
| 13 | Does the 20% ceiling count open profit? | **Yes** (equity), deposits and withdrawals removed | The ceiling triggers earlier |
| 14 | Does the error state keep advancing stops? | **No.** Existing protected positions are left to their stops | Stops stop trailing while in error |

## 3. What I can and cannot do with my tools

| Task | Can I? |
|---|---|
| Write the MQL4 source and docs, push to GitHub | **Yes** |
| Static-check the source, test the rule arithmetic in Python | **Yes** |
| Analyse CSV logs, statements and screenshots you send | **Yes** (`tools/analyze_p3_log.py`) |
| **Compile** in MetaEditor | **No** (Windows only). You compile it and send me any errors |
| **Run the Strategy Tester** | **No.** It needs MT4 and broker price history |
| **Deploy to or monitor your VPS** | **No.** I can't reach it. You run the steps in section 6 and send me what you see |

## 4. Architecture

```
Layer 1  State machine, 16 states, re-derived every tick from verified broker facts
Layer 2  Rules: structure, emergency stop, 1% risk, stages, trailing, session, errors
Layer 3  Broker layer: real orders OR a paper ledger, behind the same functions
Layer 4  Audit: Journal, events CSV, trades CSV
```

States (spec 18). A state is never assumed: `DeriveState()` reads the actual stops and tickets.

| # | State | Meaning in the bot |
|---|---|---|
| 0 | INITIALIZE | Start-up checks, self-tests, broker specs, reconciliation |
| 1 | OBSERVE | 30 minutes after attach and at each new session |
| 2 | WAIT_FOR_TREND | No agreement between M15 and H1, or the entry was rejected on this bar |
| 3 | P1_ELIGIBILITY | Trend confirmed: stop, risk, margin, spread, data and broker checks |
| 4 | P1_ACTIVE | Position 1 open, not yet protected |
| 5 | P1_PROTECTED | Position 1's +$0.25 stop is **confirmed on the order** |
| 6 | P2_ELIGIBILITY | Position 2's gates are being checked |
| 7 | P2_ACTIVE | Position 2 open, not yet protected |
| 8 | P2_PROTECTED | Position 2's +$0.25 stop confirmed **and** Position 1's stop matches it |
| 9 | P3_ELIGIBILITY | Position 3's gates are being checked |
| 10 | P3_ACTIVE | Position 3 open, not yet protected |
| 11 | P3_PROTECTED | All stops confirmed at Position 3's level |
| 12 | TRAILING_ONLY | +$0.30 per $0.60, no new entries |
| 13 | SEQUENCE_FINISHED | All positions closed; waits for a new bar |
| 14 | SESSION_HALTED | 20% ceiling or 5% cutoff reached |
| 15 | EXECUTION_ERROR | Entries suspended until you acknowledge |

## 5. WAIT, REJECT and SUSPEND (spec 27)

| Situation | Bot action |
|---|---|
| Trend unconfirmed, or no valid swing | WAIT |
| Required protective stop refused or too close | WAIT; retry as price moves; next stage never opens |
| 1% risk would be exceeded | REJECT the stage; lot size unchanged |
| Not enough margin, or lot size not allowed | REJECT |
| Stale price data, market closed, spread too wide | REJECT |
| Unconfirmed order request, broker and saved state disagree, position without a stop, stop modification that doesn't match | **SUSPEND NEW ENTRIES** (EXECUTION_ERROR) and notify |

## 6. Install and test from your Android phone (through the VPS)

**Step 0: backup (spec 24).** On the VPS: MT4 → File → Open Data Folder. Copy the `MQL4\Experts` and `MQL4\Files` folders and paste the copies into a new folder named `Backup_<date>`. Nothing existing is changed or deleted by this bot.

**Step 1: get the file onto the VPS.** In the VPS browser open the raw link, press Ctrl+S, save as exactly `XAUUSD_P_Structure.mq4` into `MQL4\Experts`. (If the browser is blocked, use the GetBot script as before.)

**Step 2: compile.** Open it in MetaEditor, press Compile. You want **0 errors**. **Send me a screenshot if there are errors.**

**Step 3: one-time MT4 settings.**
- Terminal → **Account History** tab → right-click → **All History** (the bot reads closed orders from history).
- Tools → Options → Expert Advisors → allow automated trading.
- Optional, for phone alerts: Tools → Options → Notifications → enter your MetaQuotes ID.

**Step 4: Stage A, trade-disabled simulation (start here).** Attach the bot to **one XAUUSD chart (M15)**. Use a **dedicated demo account** (the session limits count the whole account). Leave `SimulationMode = true`. Then check the **Experts** tab for:
1. `SELFTEST PASS (…)`
2. `BROKER SPEC …` (digits, tick size, tick value, lot limits, stop level and so on)
3. `started in SIMULATION (trade-disabled, paper positions only)`
4. The chart panel: **"SIMULATION (trade-disabled)"** and the state name.

Let it run through at least one full session. The paper positions walk through the whole state machine. When it has produced a few sequences, open `MQL4\Files`, find `P3_<account>_trades.csv` and `P3_<account>_events.csv`, and send them to me. I'll run the analyzer and check every stop move against the rules.

**Step 5: Stage B, Strategy Tester (spec 23).** Expert `XAUUSD_P_Structure`, symbol XAUUSD, period **M15**, model **Every tick**, about 3 months, a **deposit of $10,000 or more**, and in the expert properties **`SimulationMode = false`** (orders then go to the tester engine). Run, then vary one thing at a time: `DisplacementATRMult` 1.0 vs 1.5, `TrailTriggerDollars` 0.60 vs 1.20, `StopBufferATRMult` 0.3 / 0.4 / 0.5, `TrendStepATRMult` 0 vs 0.5. Pick settings on the first two months and judge them on the last month only. Backtests don't prove live results.

**Step 6: Stage C, supervised demo orders.** Only after Stages A and B look sound: `SimulationMode = false` on a demo account of about **$10,000 or more**, and watch the first few sequences.

**If it stops in EXECUTION_ERROR:** read the Experts log and the alert, check the account, then set `AcknowledgeErrorAndResume = true` once, re-attach, and set it back to false.

## 7. Verification checklist

Where to look: **J** = Journal (Experts tab), **E** = events CSV, **T** = trades CSV, **S** = SELFTEST, **P** = panel.

| Spec | Rule | Implemented in | How to verify |
|---|---|---|---|
| 1 | Never overwrite the existing bots | New file, magic 777001 | Old bots' trades keep their own magic number |
| 1, 24 | Demo only, no unattended live trading | `OnInit` (`IsDemo`) | Attach to a live account: it refuses |
| 2 | Gold only | `OnInit` (symbol check) | Attach to another symbol: it refuses |
| 3 | Lots 0.04 / 0.08 / 0.10, fixed | `OpenStage`, `LotOk` | **T** `lots` column; J "Size not changed" on a reject |
| 3 | Never shrink a size to fit | `OpenStage` | Reject lines name the rule that failed; the lot size is never altered |
| 4 | Observe 15–30 min first | `OnInit`, `UpdateSession` | **P**: "Observing until HH:MM" |
| 5 | Swing = 2 closes each side, completed bars only | `GroupSwings`, `BuildStructure` | **S** staircase tests; J `swing M15 HIGH … ACCEPTED/REJECTED` |
| 5 | Displacement ≥ 1.0 × M15 ATR | `GroupSwings` | J "REJECTED (displacement … below the … filter)" |
| 5 | BUY = HH + HL on M15 and H1; SELL = LH + LL; conflict = WAIT | `GroupSwings`, `TrendEligible`, `DeriveState` | **P** trend line; state 2 when they disagree |
| 6 | Own emergency stop at entry; structural level ∓ 0.4 × ATR | `StructuralStop`, `OpenStage` | **S** 3998.40 and 4001.60 vectors; **T** `initial_sl` |
| 6 | Reject if the stop is more than 2 × ATR away, wrong-sided or too close | `StructuralStop` | J reject text with the distance |
| 7 | 1% of the balance at the start of the sequence, for the whole sequence | `OpenStage` (`allow`), `PlannedRisk` | J "planned … of allowed …"; **S** allowance and gate tests |
| 7 | Open profit counts as zero; realized losses counted | `LossAtStop`, `PlannedRisk` | J reject line shows the four terms |
| 7 | Allowance not recalculated or reset | `GV("allow")`, saved at stage 1 | **T** `risk_at_entry` |
| 8 | Position 2 only after Position 1 is +$1.60, its +$0.25 stop is **confirmed**, and the trend holds | `ManageSequence`, `Prot`, `MoveStop` | **E** `STOP_MOVE … confirmed` before `ENTRY` stage 2; state 5 before 6 |
| 8 | +$1.60 from the **actual fill**; BUY on Bid, SELL on Ask | `Fav`, `ClosePx` | **S** trigger vectors; **E** prices |
| 8 | Position 1's stop matches Position 2's exact stop; both match Position 3's | `AlignStops` | **E** consecutive `STOP_MOVE` rows to the same price |
| 8 | Position 3 only when Positions 1 and 2 are open and protected | `ManageSequence` (state 8) | **E** order of events |
| 8 | No fourth position | `ManageSequence` | Stages end at 3 |
| 9 | Trailing starts only after stage three is confirmed | `StageThreeComplete`, `TRAIL_START` | **E** `TRAIL_START` appears only after the third stop move |
| 9 | +$0.30 per completed $0.60, cumulative, survives jumps | `TrailStepsDone`, `TrailTargetPrice`, `Trail` | **S** 4005.39 → 0, 4005.40 → 1, … 4007.30 → 4 |
| 9 | A failed modification is never counted as a step | `Trail`, `MoveStop` | **E** `NOT confirmed` rows; step counter unchanged |
| 10, 11, 12 | 10% milestone, 20% ceiling, 5% cutoff, broker midnight, deposits removed | `UpdateSession`, `RefreshOps` | J "session halted"; **P** session line |
| 11 | Rollover keeps the sequence and its 1% reference | `UpdateSession` | Sequence survives midnight |
| 13 | Newsday separate and disabled | `OnInit` | `NewsdayEnabled = true` is refused |
| 14 | No replacement of stopped stages, no averaging down, no reversal | `OpenStage` flags `o1`–`o3`, `DeriveState` | **E** a closed stage is never re-entered |
| 14 | A new sequence needs all closed, a new bar and a fresh confirmation | `FinishIfDone`, `DeriveState` | State 13 for the rest of that bar |
| 15 | Money from broker tick size and value, never a fixed contract size | `MoneyForMove`, `LossAtStop` | **S** money vectors; J `BROKER SPEC` line |
| 15 | Broker specs read and logged | `LogBrokerSpecs`, `SpecOk` | J `BROKER SPEC …` at start |
| 16 | Protected order entry; no naked order, ever | `OpenStage`, `BrokerOpen` | J "No order without a stop is ever sent" on a broker rejection |
| 16 | Confirm the actual order, lot size and stop | `OpenStage` verification | **E** `ENTRY` shows the confirmed stop |
| 16 | A stop modification is never assumed to have worked | `MoveStop` | **E** `confirmed` / `NOT confirmed` |
| 17 | $0.25 stop can't be placed: no next stage, no pretending | `MoveStop`, `LogBrokerSpecs` | J warning at start; "waits" reject text |
| 17 | Never loosen; never modify inside the freeze level | `MoveStop`, `MoreProt` | **S** "never loosen" vector |
| 18 | 16 explicit states | `DeriveState`, `NoteState` | **E** `STATE` rows; **P** state line |
| 19 | Persisted sequence state, restart-safe, no duplicate orders | `GV`/`SV`, `req` flag, `ReconcileBroker`, `ResolveRequest` | Restart the EA mid-sequence: it continues, no second order |
| 19 | Disagreement: don't guess, suspend entries | `ReconcileBroker` | J "not in the saved bot state" then state 15 |
| 20 | Stale data, margin, risk, session halt: no entry | `DataFresh`, `OpenStage`, `UpdateSession` | Reject lines |
| 20 | No stop loosening to fix an error | `MoveStop` | Never loosens |
| 22 | Full per-position and per-event record | `LogTrade`, `LogEvent` | CSV columns; run the analyzer |
| 22 | Win rate, expectancy, profit factor, drawdown and the rest | `tools/analyze_p3_log.py` | Run it on the CSVs |
| 23 | Test list | Section 6, Step 5 | Tester runs |

## 8. Risks and conflicts

1. **The 1% sequence risk against the fixed lots.** $1 of stop distance costs $4 on Position 1, $8 on Position 2 and $10 on Position 3. On $5,000 (1% = $50) the stop can be at most about $12.50 / $6.25 / $5.00 away, and a structural stop is usually $6–$10 away. **Position 3 will rarely open below about $8,000–$12,000.** The bot rejects it and logs why. It never shrinks a size.
2. **Wins are capped until stage three** (ambiguity 4). If Positions 2 and 3 are rejected, winners close about $1 above entry while a loser can lose its structural stop. Fund the demo account so the gate passes.
3. **The numbers resemble a test that lost.** $1.60 / $0.25 is close to the $1.75 / $0.25 run on the demo (138 trades, profit factor 0.73). The structure and the structural stops are different, so it isn't the same test.
4. **A creeping range can read as a trend.** Without a minimum difference between swings, tiny higher highs and higher lows count. `TrendStepATRMult` (not in the spec, default 0) handles this. Both outcomes are in the self-tests.
5. **There are few entries per day.** Judge it on months, not days.

## 9. Files

| File | Purpose |
|---|---|
| `mt4/XAUUSD_P_Structure.mq4` | The bot |
| `tests/p3_reference_model.py` | Spec examples, stage invariants, expected timeline |
| `tools/analyze_p3_log.py` | Performance and error report from the CSV logs |
| `MQL4\Files\P3_<account>_trades.csv` | One row per closed position (written by the bot) |
| `MQL4\Files\P3_<account>_events.csv` | Every state change, entry, stop move, exit, rejection, error |

Analyzer: `python3 tools/analyze_p3_log.py P3_<account>_trades.csv P3_<account>_events.csv`

## 10. Expected paper timeline (reference model)

BUY, bid rising 4000.00 → 4011.00, spread 0.20, gates passing:

```
bid 4000.00  P1 opened at 4000.20
bid 4001.80  P1 stop -> 4000.45    then P2 opened at 4002.00
bid 4003.70  P2 stop -> 4002.25, P1 stop -> 4002.25, then P3 opened at 4003.90
bid 4005.60  P3 stop -> 4004.15, P1 and P2 -> 4004.15, trailing starts (reference 4005.60)
bid 4006.20  all stops -> 4004.45 (step 1)
bid 4006.80  all stops -> 4004.75 (step 2)
```

Your Journal and events CSV should show the same sequence for the same prices.
