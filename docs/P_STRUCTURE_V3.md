# XAUUSD_P_Structure v3.00: implementation of final master spec v2.2

**Status: written, statically checked, NOT compiled in MetaEditor, NOT run in MT4, NOT backtested.**
Demo only. Simulation by default. No claim of profitability. The reported prior PF 0.73 (138 trades) is a warning, not a result this work reproduced.

Source lines below ("L49") refer to the line numbers of `XAUUSD_P_STRUCTURE_FINAL_MASTER_SPECIFICATION_v2.2.md` as received.

## 1. What exists, and what evidence backs each piece

| Deliverable (spec G, L110) | File | Evidence actually produced |
|---|---|---|
| Revised MQ4, new versioned file | `mt4/XAUUSD_P_Structure_v3.mq4` (~2,200 lines, build 3.00) | `tools/mq4_lint.py`: no hard problems. `tools/mq4_typecheck/run_typecheck.py` (g++ against MT4 API stubs): passes. **Neither is a MetaEditor compile.** |
| Independent reference model | `tests/p3_reference_model_v3.py` | 100 checks pass. Mutation check: reintroducing the v2.00 float compare, removing the early-closure latch, letting a timeout clear an intent, or using strict `>` for displacement each makes tests fail. |
| Test vectors | same file + `SelfTestsPass()` in the EA (46 checks, same numbers, incl. cross-language checksum constants) | The EA self-test has **never been executed**; it runs when you attach the EA. |
| Baseline config | `config/p_structure_baseline.json` | Valid JSON; mirrors the EA inputs. Not read by the EA (MT4 has no JSON input); values must be entered as inputs or a `.set` preset. |
| Analyzer | `tools/analyze_p3_log.py` (unchanged) | Verified on a synthetic file with the v3 CSV header. |
| Change log Q1-Q14 | section 3 | |
| Compile log | **not producible here** | You must compile in MetaEditor and send the log. |
| Tester reports | **not producible here** | Needs MT4. |
| CSV audit schema | section 6 | |
| Deployment / rollback | section 7 | |

Bug found and fixed by this work: v2.00 compared prices as floats (`Fav(...) >= TriggerDollars`). In floating point `4003.60 - 4002.00 >= 1.60` is **False** (1.599999999999909), so exact-threshold P2/P3 triggers and trail steps fired one tick late. v3 compares integer ticks everywhere. The lint also flagged v2.00 for calling `ShowStatus()` before it is declared; current MetaEditor usually tolerates that, but if v2.00 failed to compile, that is the first suspect. v2.00 was left untouched.

## 2. Contradictions and blockers (spec L(ine), proposed resolution, what I did)

1. **L49 vs L52/L50: acknowledgment.** L49 says "Manual acknowledgment cannot bypass unresolved state"; L52 allows resume "after explicit acknowledgment". *Resolution implemented:* the acknowledge input only clears the error latch, and is refused while any intent, exit obligation, unknown owned order or ownership flag remains.
2. **L65 vs L126: reserves.** L65: "no unvalidated zero default" for costs/slippage and block demo entries until configured; L126: use provisional reserves so demo does not deadlock. *Resolution:* provisional g=0.30, h=0.20 (inputs), commission and financing default 0 but `ReservesConfirmed=false` **blocks every broker demo order** (simulation and tester exempt). These numbers are my guesses, not calibrated.
3. **L61 "MODE_TICKSIZE documented in points".** In practice it returns price units on most brokers. *Resolution:* the EA refuses to start if tick size is below the point, not a whole number of points, or above 0.25, instead of guessing. Verify on your broker (the BROKER SPEC log line).
4. **L122 persistence / GlobalVariablesFlush.** The spec asks for durable flush and a journal but the flush behaviour of terminal globals is not guaranteed. *Resolution:* state lives in two alternating checksummed files (read back and verified before every external send) plus an append-only journal; terminal globals are used only for the lock. Not tested against a real crash.
5. **L122 cross-VPS lock.** A terminal global cannot coordinate two VPSs. *Resolution:* terminal lock + operational rule (one authorized terminal). A stale lock after a crash needs `OperatorReleaseLock=true` once; I did not auto-take-over.
6. **L20 vs H1 history.** H1 swings use M15 ATR known at each H1 confirmation, so the EA needs M15 history covering the whole H1 look-back. If the broker has less history the structure returns WAIT (fail closed).
7. **L26 timer semantics.** "15 minutes from the first blocked attempt" and "start the same timer when protection is verified" differ. *Resolution:* the timer starts when protection is fully verified. Consequence worth knowing: if the next trigger is not reached within 15 minutes of protection, P2/P3 are abandoned and the sequence becomes trailing-only. That limits how often three positions are ever opened.
8. **L67 headroom vs L65 risk, daily floor.** The 5% cutoff (L9) and the 0.95 floor in headroom are the same number; v3 derives the floor from `DailyLossCutoffPercent`.
9. **Cash-flow classification (L35, L88).** Real accounts: balance operations (type 6) are treated as external cash flow, credits (type 7) are flagged unknown and suspend additions (`CASHFLOW_UNKNOWN`). Simulation has a cash ledger key but no input to feed it.
10. **Fixed lots vs 1% gate (L8, L63).** At the illustrative $4/$8/$10 per $1 move, P3 rarely passes below roughly $8-12k balance. On a small account the bot will mostly stop at P1/P2 or reject. That is the spec working as written, not a bug.
11. **Profitability.** Section F gates need >=200 independent sequences and 12+ months of tick data. None of that exists here.

## 2b. User overlay (not in master spec v2.2): New York block

Requested after the spec: no NEW Position 1 inside a broker-server-time window (`BlockNewYork=true`, `NYBlockStartHour=19`, `NYBlockEndHour=2`, wraps midnight; same window as TrendScaler's block). It does **not** stop protection, trailing or additions to an already open sequence, and it is a gate reason `NY_BLOCK` for Position 1 only. Broker server time is not New York time (server is usually GMT+2/+3), so check your broker's offset in the Experts log; to block the whole NY session from the 15:00 server-time overlap instead, set the start hour to 15. The spec says not to change fixed parameters silently, so this is flagged as an overlay: set `BlockNewYork=false` to return to the exact spec baseline. It is a restriction, not evidence of better results.

## 3. Change log: Q1-Q14 mapped to code

| Q | Spec | v3 implementation | Status |
|---|---|---|---|
| Q1 | 2 x ATR on final tick-normalised stop | `StructuralStopT`, plus cap check against the adverse-fill price and after the real fill (`OpenStage`) | Implemented |
| Q2 | Confirmation-time swings, strict pivot, displacement from previous accepted opposing swing | `BuildSwings`/`SwConsider`, `AtrAtConfirm`, `DispOk` (inclusive, ticks) | Implemented; only the newest decisions are logged, not every historical replay decision |
| Q3 | Latest accepted M15 opposing swing per stage, no reuse | `EvaluateStage` picks `LastSwingIdx` each stage; decision snapshot logged | Implemented |
| Q4 | Option C | `EvaluateStage`/`ReasonClass`/`StageControl`/`EnterTrailing`/`TrailStep`; R, H, per-ticket base persisted | Implemented |
| Q5 | Early closure exit | `SyncTickets` -> `LatchExit(EXIT_EARLY)`; not applied after trailing latch | Implemented |
| Q6 | Protection +0.25 from actual fill | `ProtectStep`, `ProtectTargetT` | Implemented |
| Q7 | Broker-day baseline | `UpdateSession` (E0, partial/delayed flags, carry across midnight) | Implemented; midnight-gap uncertainty is covered only by the 30-minute observation, not a separate suspension |
| Q8 | Fresh swing after finish | `FreshAfterFinish` | Implemented |
| Q9 | Retry frequency | once per M15 bar (`lastbar`), 10 s eval throttle, no blocking loops | Implemented; throttles use `TimeLocal()`, not a true monotonic clock |
| Q10 | Spread <= 0.60 inclusive | `EvaluateStage` (tick compare); never applied to protection/exit | Implemented |
| Q11 | Durable intent | `OpenStage` writes+verifies intent first; `ResolveIntent` polls 2 s/5 s, strong/weak matching in open orders and history, never releases on time | Implemented, untested against a real broker |
| Q12 | Emergency recovery | `CheckProtectionIntegrity` (one restore attempt, else close), `ErrorProcedure` behaviour folded in | Implemented |
| Q13 | Equity ceiling/cutoff | `UpdateSession`, `SessionEval`, exit latched and persisted before closing | Implemented |
| Q14 | Stop advancement during error | `ManageSequence` keeps protecting in error unless ownership uncertain or state corrupt | Implemented |

## 4. Conformance matrix (honest)

| Area | Status |
|---|---|
| Integer-tick arithmetic, all price comparisons | Implemented, vectors pass in the model |
| 16 states + orthogonal flags (`err`, `exitp`, `req`, `halt`, `trl`, per-stage `o/prot`) | Implemented |
| Risk formula (g, h, costs, closed-loss per-ticket sum, intent reserve) | Implemented; reserves are provisional |
| Daily headroom from current quote | Implemented |
| Margin stress (stop-out mode percent/money, buffer, gap) | Implemented; the money-mode branch and buffer semantics are my interpretation |
| Write-ahead pending records for modify/close | Partial: persisted before send; recovery only re-reads, never repeats |
| Partial fill / partial close | Partial: detected, error + exit latch; no remainder-ticket tracking beyond closing all owned |
| Cash-flow classification | Partial: type 6 = external flow, type 7 = unknown and blocks additions; no finer classification of broker comments |
| Midnight-gap uncertainty | Partial |
| Mode-switch flatness | Implemented via separate namespaces + peek |
| Lock | Implemented (terminal scope only) |
| Crash-before/after-send recovery tests (H2) | **Not implemented as automated tests** (needs mocked broker or MT4) |
| Mocked broker failure integration tests | **Not implemented** |
| Compile log, tester reports, independent tick replay | **Not produced** |
| Market closed / weekend handling | Partial: `MODE_TRADEALLOWED` and stale-quote checks only |

## 5. Known weaknesses I would not hide

* Never compiled. Expect at least a few MetaEditor errors or warnings on first compile; the type check cannot see MQL4-specific rules (e.g. strict-mode conversions, struct/array restrictions).
* `Persist()` runs every tick when state is dirty; file I/O cost on a slow VPS is unmeasured.
* The stress-margin and slippage numbers are provisional guesses. Do not set `ReservesConfirmed=true` until you have broker fee data and observed fills.
* Q4 timer semantics (item 7 above) reduce multi-position sequences.
* Strategy edge is unproven; v2.2's own section F says so.

## 6. CSV audit schema

All files are written to `MQL4\Files`. Times are broker server time and UTC (`gmt_offset_s` = server minus UTC). No credentials are ever logged.

* `P3V3_<account>_events.csv`: `time_broker, time_utc, gmt_offset_s, mode, sid, state, kind, stage, ticket, price, sl, note`. Kinds: START, STATE, SESSION, MILESTONE, SWING, DECISION (quote, ATR, swing, stop, risk, headroom, projected loss, stress margin, trend, gate), ENTRY, ADOPT, INTENT_CLEAR, PROTECTED, STOP_MOVE, TRAIL_START, TRAIL_CROSSED, EXIT, EXIT_LATCH, CLOSE_ALL, SEQ_END, EXEC_ERROR, ERR_FIX, ERR_CLOSE, ERR_ACK, NOTIFY, REJECT, SPEC_CHANGED.
* `P3V3_<account>_trades.csv` (same names the analyzer reads): `close_time, mode, sid, stage, dir, ticket, open_time, entry, lots, initial_sl, last_sl, exit_price, exit_reason, gross, commission, swap, net, spread_entry, slippage, margin, risk_at_entry, swing, atr, session, entry_reason, close_time_utc, gmt_offset_s`.
* `P3V3_<MODE>_<account>_<magic>_journal.log`: append-only write-ahead lines (intent, pending modify/close, latch, adoption, errors).
* `..._A.sav` / `..._B.sav`: alternating state slots, `GEN|n`, `name|value` lines, `#CHK|checksum`.

## 7. Deployment and rollback

1. **Archive first** (spec G): copy the whole MT4 data folder (File > Open Data Folder) including `MQL4\Experts`, `MQL4\Files`, `templates`, `profiles`, presets and logs; hash the archive (`certutil -hashfile archive.zip SHA256`) and keep a restored test copy. Do not change TrendScaler or any existing bot.
2. Put `XAUUSD_P_Structure_v3.mq4` in `MQL4\Experts` (raw GitHub link + browser save, or the GetBot script you already used), compile in MetaEditor, **send me the full compile log**.
3. Dedicated demo account, Account History = All History, one M15 XAUUSD chart, `SimulationMode=true`. Check the Experts log for `SELFTEST PASS` and `BROKER SPEC`. If self-tests fail, send the log; do not proceed.
4. Run simulation for at least several broker days, review the events CSV with `tools/analyze_p3_log.py`.
5. Broker orders only after: you confirm commission/swap schedule, set the reserve inputs from real fills, set `ReservesConfirmed` and `MarginModelConfirmed`, and set `SimulationMode=false` on a demo account. Never on a live account (the EA refuses).
6. **Rollback:** set `ManualHalt=true` (stops new entries, keeps managing stops), let owned positions close by their stops or close them yourself after checking, then remove the EA. Do not remove it while positions are open without confirming each has a stop. Restore the archive copy only after flat. State namespaces for SIM/DEMO/TEST are separate; switching mode requires the previous mode to be flat.

## 8. Operator checklist for the first run

* Expect `STATE ... OBSERVE` for 30 minutes.
* If you see `EXECUTION_ERROR` or `INTENT UNRESOLVED`, do not click through it: read the Journal line, check the account, then use the acknowledge or nonce inputs as documented in the inputs list.
* Send me: compile log, the first `SELFTEST` and `BROKER SPEC` lines, and the events CSV after a few days.
