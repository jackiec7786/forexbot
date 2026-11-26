# XAUUSD_P_Structure: build notes (master spec v1.0, Nov 26, 2026)

`mt4/XAUUSD_P_Structure.mq4` is the bot built from the user's pre-programming specification. **Demo only**, its own magic number (**777001**), separate from `XAUUSD_TrendScaler` (333333) and `P_ThreePosition` (444444).

**The specification was received cut off inside section 15** ("All quoted movements re…"). Everything through section 15's first rules is built. Anything after that (logging format, backtest and deployment requirements, acceptance tests) still needs to be sent.

## Not compiled yet

MetaEditor isn't available where this was written. Static checks passed (brackets balance, no undefined or duplicate functions, no name clashes with MT4's built-ins) and the swing-grouping rule was tested in Python on synthetic paths. **Compile it in MetaEditor first.**

## How each section is built

| Spec | Built as |
|---|---|
| 1, 2 | Gold only. Refuses to run on a non-gold chart. **Refuses to run on a live account** (`IsDemo()`; the Strategy Tester is allowed) |
| 3 | Fixed lots 0.04 / 0.08 / 0.10, never changed. A size the broker doesn't allow, or a stage that doesn't fit, is **rejected**, not shrunk |
| 4 | Observes 30 minutes after attach and at each new session before Position 1. BUY / SELL / WAIT from the structure |
| 5 | M15 and H1 closing-price swings (two completed closes each side). Swings must be at least 1.0 × M15 ATR(14) from the previous accepted swing. HH + HL = BUY, LH + LL = SELL, both timeframes must agree. Every accepted or rejected swing is logged |
| 6 | Each position opens **with** its own emergency stop: newest accepted M15 swing low/high ∓ 0.4 × ATR, at most 2 × ATR from entry. No valid swing, wrong side of price, too close for the broker, or too far: entry rejected. If the broker refuses the order with a stop, no position opens |
| 7 | 1% of the balance at the start of the **whole sequence**, saved with the sequence. Combined planned risk = realized losses + open positions' loss at their current stops (profit counts as zero) + this position's loss at its stop + costs. Checked separately before each stage |
| 8 | Stage logic exactly as written: +$1.60 → stop at entry +$0.25 → next position. Position 2's profit stop moves Position 1's stop to the same price. Position 3's moves both. Uses the actual fill. BUY triggers on Bid, SELL on Ask. A stop change counts only after the broker confirms it |
| 9 | After stage three is protected: +$0.30 on all surviving stops for each further $0.60, counted from a saved reference with a saved step counter. A failed modification never counts as a step |
| 10–12 | Session = broker day (00:00 server time). 10% milestone is recorded, **20%** closes everything and halts, **5%** loss cutoff closes everything and halts. Deposits and withdrawals are removed. Rollover keeps managing open positions (`CloseSequenceAtRollover = false`) |
| 13 | Newsday is **disabled**. The bot refuses to start with `NewsdayEnabled = true` |
| 14 | No replacement of stopped-out stages, no averaging down, no reversal. A new sequence needs all positions closed, a new bar, a new confirmation and a passed risk check |

State is saved in terminal global variables, so a restart continues the sequence. If the saved state is missing but bot orders are open, the sequence is rebuilt from the orders' comments.

## Choices the spec left open (all inputs)

- Displacement is measured against the **previous accepted swing**; the same M15 ATR is used for both timeframes.
- The 2 × ATR distance limit applies to the **final stop** (swing plus buffer).
- One entry attempt per completed M15 bar. Stage attempts every 10 seconds.
- `CostPerLotUSD` and `SlippageAllowance` default to 0 (MetaQuotes-Demo has no commission).
- `MaxSpreadDollars = 0.60` is the broker-execution check.
- `TrendStepATRMult` (**not in the spec**, default 0 = spec exactly): highs and lows must differ by at least this × ATR to count as higher or lower. Without it, small noise in a sideways market can read as a trend.
- `CloseLeftoverWhenP1Gone` (**not in the spec**, default false).

## Conflicts to know about before running it

1. **The 1% sequence risk and the fixed lots.** One dollar of stop distance costs $4 on Position 1, $8 on Position 2 and $10 on Position 3. On a $5,000 account (1% = $50) the stop can be at most about $12.50 / $6.25 / $5.00 away. A structural stop is usually 1.4–2 ATR away (about $6–$10), so **Position 3 will rarely open on $5,000**. Position 3 needs roughly $8,000–$12,000 at a typical gold ATR of $4–$6. The bot rejects and logs each case. It never shrinks a size.
2. **Wins are capped until stage three.** Trailing starts only after Position 3 is protected. If Positions 2 and 3 are rejected, a winner closes at entry +$0.25, about $1 on Position 1, while a loser can lose its structural stop (about $20–$40). That can't be profitable at any realistic win rate. **Fund the demo account so the gate passes.**
3. **The numbers resemble a test that lost.** $1.60 / $0.25 is close to the $1.75 / $0.25 run on the demo (138 trades, profit factor 0.73, average win $5.87). The structure filter and structural stops are different, so it isn't the same test, but small locked profits are the same.
4. **If Position 1's stop is hit while Position 2 is open,** Position 2 stays open with its structural stop. The spec has no leftover rule. The 1% gate bounds that loss.
5. **Session limits count the whole account.** Use a **dedicated demo account**, as the spec says, so other bots' trades don't trigger the cutoff.

## Testing

Run the Strategy Tester before the demo: expert `XAUUSD_P_Structure`, symbol XAUUSD, period **M15**, model **Every tick**, about 3 months, spread 20, and a **deposit of $10,000 or more**. Compare `DisplacementATRMult` 1.0 against 1.5, `TrailTriggerDollars` 0.60 against 1.20 and `TrendStepATRMult` 0 against 0.5. Check the Journal for rejected stages. There are few entries per day, so judge it on months of data, not days.
