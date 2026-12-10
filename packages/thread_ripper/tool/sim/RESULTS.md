# Playback rules on weak links: simulation results

What this is: a simulator (`tool/sim/`) that drives the app's own rule
classes (`RipperQualityWatch`, `RipperPace`, `RipperSpeedMemory`,
`RipperSpeedMeter`, and for the long profile `RipperLinkSpeed`) against
synthetic links, and a sweep of their parameters. All numbers below are
from the model; section 6 says what they do and do not mean for a real
train or aircraft.

Run it (from `packages/thread_ripper`; each run takes 0.5 to 3 minutes, so
run it in the background):

```
dart run tool/sim/calibrate.dart                # the link each scenario gets
dart run tool/sim/trace.dart A 3 [reuse] [long] [v]   # one session's events
dart run tool/sim/sweep.dart base|oat|descent [reuse] [mech] out.json
dart run tool/sim/sweep.dart validate|alt|air out.json "today" "downAt=1 least=300" ...
dart run tool/sim/sweep.dart airoat out.json "linkRule least=600 most=1200"
```

## The model

### Links

| | what | built from |
|---|---|---|
| A | train 300 km/h, roof-level throughput | Polycorn (NSDI 2023) carrier A quartiles 2.56 / 6.48 / 12.42 Mbit/s; Wang et al. (MobiCom 2019) Table 3 at 300 km/h: handover every 13.7 s lasting 0.16 s, failed handovers 1.8 per 150 s (0.96 radio-link failure of 2.09 s, 0.84 NAS recovery of 3.98 s) |
| B | train 350 km/h, phone-level throughput | Table 3 at 350 km/h: 2.22 Mbit/s mean outside handovers (median set to 2.2); handover every 8.6 s lasting 0.21 s; failures 3.49 per 150 s (2.00 RLF of 1.91 s, 1.49 NAS of 5.49 s) |
| C | A plus tunnels | tunnels are an **assumption**: 3 an hour (Poisson), 30-180 s each |
| D | steady 1.5 Mbit/s, rare outages | **assumption**: small drift, one 2-8 s outage per 10 min |
| E | steady 20 Mbit/s | control |
| F | airliner, GEO satellite Wi-Fi, median 2.0 Mbit/s | docs/thread-ripper.md 2026-11-24/29: TCP 0.86-3.66 Mbit/s (787, 2023), 3.0-4.8 Mbit/s probes on the owner's flight; RTT median 976 ms, first byte 1.4 s; 7 outages in 7.6 h, median 77 s, max 2 min; 3 % failed heartbeats |
| F2 | F at the low end, median 0.9 Mbit/s | as F |

How a trace is made (link.dart): log-throughput = location + slow drift
(Ornstein-Uhlenbeck, 60 s time constant; F: 300 s) + a per-cell level drawn
anew at every handover + a fast term redrawn every 0.2 s, sized so that
about a quarter of 0.2 s intervals are under half or over twice the second
before (Polycorn: 26.4 % / 22.6 %; the model gives 23.6-24.4 %). The
location is calibrated so that the median of 1-s averages (outages
included) hits the target; the spread was set to approach the published
quartiles (A gives 3.2 / 7.1 / 14.4 on a 6-h check trace against
2.56 / 6.48 / 12.42: the lower quartile is a little high). A failed
handover takes the link away for a log-normal time around the measured
mean (clipped to 1-10 s) plus 0-3 s more for the download (TCP stays stuck
15-19x longer than the radio outage, JSAC 2020; the app opens a second
connection for a piece that brought nothing for 2-3 s). Same +0-3 s for a
tunnel.

**Assumptions in the links**, beyond the published figures: the shape of
the throughput process (log-normal, its split between drift, cell and fast
parts and their time scales); B's spread (smaller than A's: nothing
published for a phone's spread); C's tunnels; D, E entirely; for F the
median (2.0), the spread (drift sd 0.3 over 300 s, fast sd 0.35), the long
outages uniform 30-120 s at 0.92 an hour (from 7 in 7.6 h, median 77 s,
longest 2 min, but only one record), short drops of 2-6 s ten an hour
(standing for the 3 % failed heartbeats) and 4 s from every open to its
first byte (about three requests in a row at the measured 1.4 s first
byte); F2 is F at 0.9. For trains the open delay is 0 (the sweep was done
before F was added; with 185 ms round trips it would be about 0.5 s per
open, small next to the 1 s a change costs anyway).

Robustness scenarios (other guesses for the guessed parts): A2 = A with
carrier B's quartiles (median 10.67); A3 = A with a 15-s drift instead of
60 s; B2 = B plus 6 tunnels an hour; D2 = a steady 2.5 Mbit/s link.

### Player (session.dart; file references are to the app's code)

- Videos of 3, 10 and 30 min in random order, back to back, watched to the
  end, 60 min of wall time per session. Quality set: 1080P. Ladder
  (picture) 400k / 900k / 1.8M / 3.0M plus 64 kbit/s sound.
- mpv's cache: reads while under the target, stops at the target in
  seconds or at the byte cap (bitrate x target x 1.25, **at most 96 MiB**:
  263 s of 1080P, 432 s of 720P, in every scenario), reads again once 30 s
  under the target. Target = RipperPace.ahead in 30-s steps, every 10 s.
- The proxy: first window of a request 256 KiB, then about 4 s of the link
  (512 KiB to 4 MiB, at most twice the one before), one window ahead while
  mpv does not read. Windows mpv waited on go through the real
  `RipperSpeedMeter` (1 MiB, 3 s, restart every 8 s, 90 s gap); a window
  that had arrived when mpv took it gives a burst sample (`burst`,
  256 KiB least) and ends the run.
- Samples go to the watch except in the second a change takes and in a
  video's last 30 s, and to `RipperSpeedMemory` (start quality of the next
  video).
- Backstop (`_watchFlightPicture` / `flightLower`): +1 per second waiting,
  -0.25 per second playing, seconds with no byte for 5 s not counted; at
  `backstopWait` (+10 s before the video first played since it was opened)
  lower to the best below that a sustained speed of the last 30 s carries
  with headroom 2, else one step; straight to the lowest when the last such
  lowering of the same video was within 3 min. This is what the app does
  (`FlightMode.lowerFrom`), slightly more than "one step down".
- A change: 1 s frozen, everything ahead thrown away, the video opened
  again at the playhead (pace and backstop start over, as at every open).
  Start and resume: play once 1 s / `pauseWait` s are buffered. A stream
  breaks when mpv reads and nothing has arrived for 180 s (the slow-link
  piece retry window); in the model that happens about 0.05 times an hour,
  in C only.
- "reuse": on a change, what was buffered of the old quality is kept in a
  per-quality byte cache (64 MiB in all, trimmed nearest the playhead
  first, 5 min); going back to a quality makes what is kept available at
  once (or once the download reaches it); a reopening after a break keeps
  the buffer.
- Long profile (`linkRule`, for F/F2): no watch; `RipperLinkSpeed(headroom
  2)` notes every sample, picks the start (or the quality played within
  10 min), raises only (playing, >= 20 s buffered, >= 60 s left, >= 3 min
  since the last change); only the backstop lowers, and a lowering clears
  the samples (`FlightMode.lowered`). Bounds least 600 / most 1200.
- `downAhead` (**simulator only, not in the app**): a sustained sample that
  would lower the quality is not passed to the watch while more than this
  many seconds are buffered. Default off. See finding 0.

### Metrics and score

Per session: stall share = all waiting (starts, reopenings, the 1-s change
freeze, stalls) over wall time; stalls/h = times playback ran dry
mid-video; log-utility = time-weighted mean of ln(picture bitrate / 400k)
over played time (360P 0, 480P 0.81, 720P 1.50, 1080P 2.01);
changes/h; waste = bytes downloaded / bytes played, not counting what was
buffered for the video playing when the session ended.

score = Pensieve's QoE_log (Mao et al., SIGCOMM 2017, after Yin et al.
2015) per 4-s chunk of media played:
`util - 2.66 * 4 * waiting_s / played_s - 4 * sum|delta ln bitrate| / played_s`.
1 % of time waiting costs about 0.11, one 720P<->1080P change an hour about
0.0006 (Pensieve's own weight; changes are cheap in it).
"strict" = a stall-averse variant: rebuffer weight doubled (5.32) and every
change costs 1.0 more on top of its step. A recommendation has to hold
under both.

Seeds: tuning (one-at-a-time sweep, coordinate descent) on seeds 1-40,
all reported tables on 60 **fresh** seeds (101-160). Every configuration
runs on the same link traces and video lists, so differences are paired
seed by seed; "beyond noise" = more than 2 standard errors of the paired
difference (and at least 0.005).

### Sanity checks (passed)

- E, today's rules: 1080P all the time, 0 stalls, 0.03 % waiting (the
  start of each video), 0 changes.
- D (1.5 Mbit/s), today's rules: settles on 480P (0.96 Mbit/s with sound;
  720P at 1.86 is not carried), 1.9 changes/h, mostly in the first video
  of a session (it starts at 1080P with no speed known; the backstop takes
  it down).
- Two bugs were found by looking at results that looked wrong and fixed
  before any table here: a window cut short at a file's end was reported to
  the meter at full size (a 2.8 Mbit/s "sustained" sample on a 1.5 Mbit/s
  link, the next video started at 720P); a window after such a one shrank
  toward zero (an endless loop on the long profile).

## Findings

### 0. The largest effect is not a parameter: the watch lowers with minutes buffered

In today's rules a lowering needs two sustained samples under 1.2x the
bitrate. Sustained samples arise whenever mpv is filling its cache (it
reads faster than the link delivers), not only when playback is short of
data. On a train link mpv is filling most of the time, the samples swing
with the link, and the watch lowers with 150-250 s buffered (trace of A,
seed 3: `1080P -> 480P pos 145 ahead 175`). The lowering throws that buffer
away, the reopened quality starts from nothing, the next outage stalls it,
and on the way back up the same thing happens again.

Passing such a sample to the watch only while 10 s or less is buffered
(`downAhead=10`, simulator only) is worth +0.49 to +0.57 on A, B, C and
+0.20 / +0.08 on F / F2, with less waiting on A/C/F, a third to two thirds of
the changes, waste from 1.34-1.65 down to 1.06-1.27; it is neutral on D, D2, E.
On B2 (the worst link) it waits 0.9 % more of the time for a much higher
quality; still better under the strict score. It is the one change I
would look at first; it is a mechanism change (a guard in
`VideoDetailController.onRipperSpeed`, or the "playback stands still"
condition inside the watch), not a value, and it changes which parameter
values are safe (see upRest below).

### 1. How today's defaults do (60 fresh seeds; mean, sd across seeds)

| | score | strict | stall % | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| A | 1.278 (0.38) | 1.129 | 1.25 | 3.0 | 1.425 | 12.4 | 1.42 |
| B | 0.383 (0.18) | 0.130 | 2.14 | 5.8 | 0.633 | 17.5 | 1.65 |
| C | 1.221 (0.44) | 0.915 | 2.65 | 3.2 | 1.526 | 10.7 | 1.34 |
| D | 0.738 (0.03) | 0.682 | 0.50 | 1.5 | 0.794 | 1.9 | 1.02 |
| E | 2.012 (0.00) | 2.009 | 0.03 | 0.0 | 2.015 | 0.0 | 1.00 |
| F, auto profile | 0.626 (0.19) | 0.361 | 2.35 | 1.8 | 0.889 | 6.7 | 1.26 |
| F2, auto profile | -0.136 (0.12) | -0.351 | 1.93 | 2.4 | 0.078 | 4.1 | 1.13 |
| F, long profile | 0.536 (0.23) | 0.422 | 1.04 | 0.1 | 0.649 | 1.3 | 1.04 |
| F2, long profile | -0.096 (0.08) | -0.195 | 0.92 | 0.2 | 0.003 | 0.0 | 1.00 |

Today's rules are safe (E perfect, D settles where it should) but on the
train links they change quality 11-18 times an hour, download 1.3-1.65x
what is played, and stand still 1-2.7 % of the time. Most of that comes
from finding 0. On the airliner the long profile is the stall-averse one
(1 % waiting, ~0 changes, but mostly 480P on F and 360P on F2); the auto
profile reaches 720P part of the time on F at twice the waiting.

### 2. Best robust configuration

Among **parameter values only** (no mechanism change), the configuration
that is better than today beyond noise on A, B, C, D2, A2, A3, F, F2, not
worse on D, E, and not worse on B2 beyond noise:

**`downAt = 1.0`, `least = 300` (auto profile), everything else as today**
(with "reuse" if it is built).

| vs today (paired, 60 fresh seeds) | A | B | C | D | E | F | F2 |
|---|---|---|---|---|---|---|---|
| score | +0.287±0.044 | +0.131±0.024 | +0.225±0.044 | +0.001 | 0 | +0.117±0.015 | +0.038±0.008 |
| strict | +0.326 | +0.156 | +0.305 | +0.001 | 0 | +0.157 | +0.033 |
| robustness: A2 +0.098±0.021, A3 +0.246±0.042, B2 +0.082±0.054 (strict +0.065), D2 +0.206±0.016 | | | | | | | |

Adding `upRest = 120` raises A/B/C further (+0.37 / +0.18 / +0.28) but is
**not robust**: on B2 it is -0.042 (strict -0.306), and on B the strict
score gains less than without it. upRest = 300 is in between (B2 +0.015, strict -0.137, within noise). Keep upRest at 10 min unless finding 0 is
built: with `downAhead=10` in place, upRest=120 is good on B2 too
(`upRest=120 least=300 downAhead=10 reuse`: B2 +0.468±0.059, strict
+0.388; best overall: A +0.547, B +0.684, C +0.530, F +0.199, F2 +0.079).

### 3. Each parameter: does it matter beyond noise?

From the one-at-a-time sweep around today (seeds 1-40, trains: dA/dB/dC/dD,
E always 0), the airliner sweeps around both profiles, and the fresh-seed
checks.

| parameter (today) | trains | airliner | verdict |
|---|---|---|---|
| watch headroom (1.5) | 1.35: +0.03/+0.02/+0.05 (small); >= 1.75 clearly worse (D -0.24 at 2.0) | 1.2: F -0.06 (strict -0.16); 1.35 neutral | **leave**: the small train gain does not survive B2 strict (-0.19) and 1.2 hurts F |
| downAt (1.2) | 1.0: +0.04..+0.18, robust everywhere; >= 1.3 worse | 1.0: F +0.14, F2 +0.09 | **change to 1.0** |
| upHold (20 s) | 10-30 s: within noise; 45-60 worse on C | 10-45 neutral, 60 slightly worse | leave |
| minGap (60 s) | 30-120 within noise; 180 worse on A | neutral | leave |
| upRest (600 s) | 120: +0.16/+0.10/+0.15 on A/B/C, but B2 -0.20 (strict -0.58) | neutral | leave **unless** finding 0 is built; then 120 |
| least ahead (120 s, auto) | 30/60 worse; 300: A +0.18, C +0.22, B neutral | auto: 300 neutral to +0.014; long: >= 300 all equal, 60 worse | **300 for the auto profile**; leave the long profile's 600 |
| growth (1 s/s) | 2-3 help A/C (+0.11..+0.20) when least stays 120; 0.5 worse; no effect once least = 300 | neutral | leave (least=300 does the same, more simply) |
| most ahead (600 s) | 300 worse; 900/1200 identical to 600 | identical | leave: above ~430 s the 96 MiB cap decides at 720P/1080P |
| stall wait base (4 s) | 2-6: within noise (2: A -0.06, B +0.02) | 2: F +0.03 (marginal) | leave |
| stall wait step (2 s) | 0-3: within noise | 0: +0.015 marginal | leave |
| stall wait most (10 s) | 6/15: no effect | no effect | leave |
| backstop wait (10 s) | 6: A -0.12; 8 slightly worse; 12/15 within noise | 12/15 +0.02 marginal | leave |
| reuse | +0.04..+0.05 on A/B, +0.05 C (just under 2 SE) | F +0.026, F2 +0.009 | small, consistent, never worse |

### 4. What "reuse" is worth

+0.048±0.021 on A, +0.037±0.016 on B, +0.047±0.025 on C, +0.026±0.010 on
F, nothing on D/E (no changes to undo), within noise on A2/A3/B2/D2.
Waste drops by 0.04-0.14 (B: 1.65 -> 1.51). Roughly a sixth of what
`downAt=1 least=300` gives, and a tenth of finding 0. On top of the
recommended values it is still +0.018 on B and neutral on A and C. The
"re-open after a broken stream keeps the buffer" half is essentially
untested by the model: streams break only after 180 s without a byte,
which the model's tunnels (30-180 s) reach about once in 20 hours.

### 5. Recommended values

Auto profile (RipperQualityWatch, trains and the auto-on airliner case):

- `RipperQualityWatch.downAt`: 1.2 -> **1.0**. Clear on every link.
- auto profile least ahead (`FlightMode.autoBufferSeconds`): 120 -> **300**.
  Clear on A/C/A2/A3, neutral elsewhere. Note: waste is counted for
  videos watched to the end; a viewer who leaves videos early pays for up
  to 300 s ahead of each (on 720P about 70 MB) where today it is 120 s.
- Leave: watch headroom, upHold, minGap, upRest (10 min), most ahead,
  growth, all three stall-wait figures, backstop wait 10 s.
- If finding 0 (lower only when buffer <= ~10 s) is built: then also
  `upRest` 10 min -> **2 min**; downAhead = 10 s was the best of 10/20/30/60/120
  in the descent.

Long profile (set by hand / satellite): **leave as is**. Its parameters
barely matter in the model (only least below 300 hurts), and it is the
stall-averse choice on F2. Replacing its quality rule with the watch
(`downAt=1`) gains on F (+0.21) and is even on F2 by the main score but
loses on F2 under the strict score (-0.12); a trade, not a clear gain.

Trains vs airliner on the same parameter: no conflict among the values
recommended. The only disagreement found is headroom (trains: 1.35 slightly
better; F: 1.2 worse, 1.35 neutral), which is why it stays at 1.5.

### 6. Limits of the model

What a result here says: with these rule classes, a link of this kind,
and this score, value X beats value Y on the same link traces. It ranks
values; the absolute numbers (stall %, changes/h) are not predictions for
a real trip.

What it does not say:
- The links are synthetic. The handover rates and outage lengths are
  measured (China HSR 2019 for trains, one 787 record and one paper for
  the airliner), but the shape of the throughput process, its time scales,
  tunnels, the phone's spread, and every airliner figure except the order
  of magnitude are guesses. The robustness scenarios move some guesses;
  upRest=120 was found to flip sign under one of them, so other untested
  guesses could flip other results.
- TCP is not simulated: the link capacity is delivered as it comes, minus
  outages, plus a fixed 0-3 s stuck time after each failed handover or
  tunnel. Slow start after each outage, loss recovery, competing
  connections, and the proxy's 4-connection pieces are not modelled; the
  sustained samples here are cleaner than real ones may be.
- mpv is a buffer with a byte cap and a resume threshold. Demuxing, the
  audio track, keyframes, seeks, the exact cost of a reopen (fixed 1 s
  here) and the EDL quality switch (which might make changes cheaper) are
  not modelled. The 1 s freeze per change matters to the result; if a
  change in the real app costs 3 s, the gains of fewer changes are larger.
- Viewers here watch every video to the end at 1x, never seek, pause or
  leave the app; the playback-rate handling is not exercised.
- Start quality: `RipperSpeedMemory` was used as is. Traces show burst
  samples of 15-20 Mbit/s on A raising the known speed, the next video
  starting at 1080P, and being lowered within seconds; that is a candidate
  for its own look but was not swept (shared file, out of scope).
- `RipperLinkTuner` (connections, timings, buffer growth after a long
  outage) is not modelled; the auto profile's least ahead is the fixed
  120 s here.
- The score weights are the ABR literature's; the strict variant shows
  where a choice depends on them (upRest).

## Tables (60 fresh seeds, 101-160)

### Paired differences, trains (A-E)

Paired difference against **today** (score ± standard error; strict in brackets); **bold** = beyond 2 SE.

| config | A | B | C | D | E |
|---|---|---|---|---|---|
| reuse | **+0.048±0.021 [+0.059]** | **+0.037±0.016 [+0.053]** | +0.047±0.025 [+0.069] | +0.000±0.000 [+0.000] | +0.000±0.000 [+0.000] |
| downAt=1 | **+0.176±0.039 [+0.198]** | **+0.083±0.026 [+0.074]** | **+0.105±0.036 [+0.132]** | +0.000±0.000 [+0.000] | +0.000±0.000 [+0.000] |
| downAt=1 least=300 | **+0.287±0.044 [+0.326]** | **+0.131±0.024 [+0.156]** | **+0.225±0.044 [+0.305]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| downAt=1 least=300 reuse | **+0.279±0.043 [+0.319]** | **+0.148±0.027 [+0.178]** | **+0.228±0.047 [+0.318]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| downAt=1 upRest=120 least=300 | **+0.369±0.044 [+0.399]** | **+0.184±0.023 [+0.135]** | **+0.284±0.053 [+0.345]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| downAt=1 upRest=300 least=300 | **+0.327±0.042 [+0.361]** | **+0.155±0.024 [+0.145]** | **+0.267±0.049 [+0.344]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| downAhead=10 | **+0.509±0.045 [+0.576]** | **+0.565±0.043 [+0.613]** | **+0.494±0.052 [+0.606]** | +0.000±0.000 [+0.000] | +0.000±0.000 [+0.000] |
| downAt=1 least=300 downAhead=10 | **+0.544±0.046 [+0.616]** | **+0.537±0.041 [+0.573]** | **+0.514±0.053 [+0.639]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| upRest=120 least=300 downAhead=10 reuse | **+0.547±0.044 [+0.615]** | **+0.684±0.036 [+0.730]** | **+0.530±0.055 [+0.672]** | +0.001±0.001 [+0.001] | +0.000±0.000 [+0.000] |
| headroom=1.35 downAt=1 least=300 | **+0.321±0.042 [+0.356]** | **+0.101±0.027 [+0.080]** | **+0.222±0.045 [+0.284]** | **+0.005±0.002 [+0.005]** | +0.000±0.000 [+0.000] |

### Paired differences, other guesses for the link (A2, A3, B2, D2)

Paired difference against **today** (score ± standard error; strict in brackets); **bold** = beyond 2 SE.

| config | A2 | A3 | B2 | D2 |
|---|---|---|---|---|
| reuse | -0.000±0.003 [+0.001] | +0.014±0.013 [+0.016] | +0.033±0.034 [+0.059] | -0.004±0.002 [-0.002] |
| downAt=1 | **+0.029±0.013 [+0.035]** | **+0.118±0.030 [+0.128]** | +0.047±0.045 [-0.019] | **+0.209±0.015 [+0.231]** |
| downAt=1 least=300 | **+0.098±0.021 [+0.117]** | **+0.246±0.042 [+0.287]** | +0.082±0.054 [+0.065] | **+0.206±0.016 [+0.228]** |
| downAt=1 least=300 reuse | **+0.095±0.021 [+0.115]** | **+0.246±0.042 [+0.286]** | **+0.138±0.050 [+0.171]** | **+0.206±0.016 [+0.228]** |
| downAt=1 upRest=120 least=300 | **+0.106±0.023 [+0.124]** | **+0.291±0.040 [+0.325]** | -0.042±0.060 [-0.306] | **+0.206±0.016 [+0.228]** |
| downAt=1 upRest=300 least=300 | **+0.100±0.022 [+0.118]** | **+0.270±0.042 [+0.309]** | +0.015±0.058 [-0.137] | **+0.206±0.016 [+0.228]** |
| downAhead=10 | **+0.136±0.023 [+0.161]** | **+0.410±0.041 [+0.472]** | **+0.302±0.070 [+0.185]** | **+0.209±0.015 [+0.230]** |
| downAt=1 least=300 downAhead=10 | **+0.148±0.024 [+0.175]** | **+0.409±0.043 [+0.470]** | **+0.403±0.070 [+0.351]** | **+0.210±0.016 [+0.232]** |
| upRest=120 least=300 downAhead=10 reuse | **+0.142±0.024 [+0.167]** | **+0.417±0.042 [+0.474]** | **+0.468±0.059 [+0.388]** | **+0.198±0.016 [+0.219]** |
| headroom=1.35 downAt=1 least=300 | **+0.108±0.021 [+0.126]** | **+0.272±0.044 [+0.312]** | -0.032±0.054 [-0.187] | **+0.346±0.016 [+0.362]** |

### Paired differences, airliner, auto profile (watch, configuration's own bounds)

Paired difference against **today** (score ± standard error; strict in brackets); **bold** = beyond 2 SE.

| config | F | F2 |
|---|---|---|
| reuse | **+0.026±0.010 [+0.056]** | +0.009±0.005 [+0.017] |
| downAt=1 | **+0.111±0.016 [+0.144]** | **+0.036±0.008 [+0.032]** |
| downAt=1 least=300 | **+0.117±0.015 [+0.157]** | **+0.038±0.008 [+0.033]** |
| downAt=1 least=300 reuse | **+0.121±0.015 [+0.171]** | **+0.046±0.009 [+0.051]** |
| downAt=1 upRest=120 least=300 | **+0.119±0.015 [+0.159]** | **+0.038±0.008 [+0.033]** |
| downAt=1 upRest=300 least=300 | **+0.119±0.015 [+0.159]** | **+0.038±0.008 [+0.033]** |
| downAhead=10 | **+0.201±0.019 [+0.249]** | **+0.077±0.014 [+0.077]** |
| downAt=1 least=300 downAhead=10 | **+0.213±0.020 [+0.259]** | **+0.081±0.014 [+0.077]** |
| upRest=120 least=300 downAhead=10 reuse | **+0.199±0.019 [+0.247]** | **+0.079±0.014 [+0.078]** |
| headroom=1.35 downAt=1 least=300 | **+0.148±0.019 [+0.140]** | **+0.057±0.013 [+0.026]** |

### Paired differences, airliner, long profile (bounds 600/1200)

Baseline is today's long profile (RipperLinkSpeed rule). Rows without `linkRule` use RipperQualityWatch with the long bounds; `today` is the auto profile.

Paired difference against **least=600 most=1200 linkRule** (score ± standard error; strict in brackets); **bold** = beyond 2 SE.

| config | F | F2 |
|---|---|---|
| least=600 most=1200 reuse linkRule | +0.000±0.000 [+0.000] | +0.000±0.000 [+0.000] |
| least=600 most=1200 | **+0.100±0.030 [-0.032]** | **-0.041±0.011 [-0.158]** |
| downAt=1 least=600 most=1200 | **+0.206±0.027 [+0.099]** | -0.004±0.017 [-0.121] |
| downAt=1 least=600 most=1200 reuse | **+0.206±0.027 [+0.104]** | +0.004±0.016 [-0.104] |
| downAt=1 least=600 most=1200 downAhead=10 | **+0.301±0.028 [+0.199]** | +0.039±0.021 [-0.078] |
| today | **+0.090±0.032 [-0.061]** | **-0.040±0.012 [-0.156]** |

### Absolute values per scenario

score and strict: mean (sd across seeds) [10th, 90th percentile]; the other columns are means.

**A**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 1.278 (0.38) [0.82, 1.78] | 1.129 | 1.25 (0.64) | 3.0 | 1.425 | 12.4 | 1.42 |
| reuse | 1.326 (0.36) [0.88, 1.80] | 1.188 | 1.16 (0.60) | 2.8 | 1.463 | 12.0 | 1.36 |
| downAt=1 least=300 | 1.565 (0.35) [1.11, 1.99] | 1.455 | 0.94 (0.59) | 2.3 | 1.674 | 8.0 | 1.28 |
| downAt=1 least=300 reuse | 1.557 (0.36) [1.03, 1.99] | 1.448 | 0.93 (0.59) | 2.4 | 1.665 | 7.9 | 1.26 |
| downAt=1 upRest=120 least=300 | 1.647 (0.27) [1.29, 1.99] | 1.528 | 1.00 (0.64) | 2.5 | 1.764 | 8.8 | 1.28 |
| downAhead=10 | 1.787 (0.25) [1.40, 2.01] | 1.705 | 0.72 (0.59) | 2.0 | 1.869 | 4.3 | 1.06 |
| downAt=1 least=300 downAhead=10 | 1.821 (0.20) [1.51, 2.01] | 1.745 | 0.67 (0.55) | 2.0 | 1.897 | 3.5 | 1.07 |

**B**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 0.383 (0.18) [0.17, 0.63] | 0.130 | 2.14 (0.66) | 5.8 | 0.633 | 17.5 | 1.65 |
| reuse | 0.419 (0.19) [0.16, 0.67] | 0.183 | 1.99 (0.56) | 5.1 | 0.653 | 17.6 | 1.51 |
| downAt=1 least=300 | 0.513 (0.23) [0.17, 0.78] | 0.286 | 1.93 (0.70) | 5.5 | 0.740 | 15.2 | 1.62 |
| downAt=1 least=300 reuse | 0.531 (0.24) [0.17, 0.79] | 0.308 | 1.90 (0.68) | 5.2 | 0.754 | 15.1 | 1.50 |
| downAt=1 upRest=120 least=300 | 0.567 (0.19) [0.34, 0.80] | 0.265 | 2.53 (0.79) | 7.0 | 0.867 | 21.5 | 1.83 |
| downAhead=10 | 0.948 (0.34) [0.49, 1.40] | 0.743 | 1.77 (0.72) | 5.5 | 1.151 | 11.5 | 1.27 |
| downAt=1 least=300 downAhead=10 | 0.920 (0.33) [0.55, 1.37] | 0.703 | 1.87 (0.75) | 5.8 | 1.136 | 11.3 | 1.31 |

**C**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 1.221 (0.44) [0.62, 1.76] | 0.915 | 2.65 (1.94) | 3.2 | 1.526 | 10.7 | 1.34 |
| reuse | 1.268 (0.37) [0.83, 1.76] | 0.983 | 2.46 (1.78) | 3.2 | 1.552 | 10.9 | 1.28 |
| downAt=1 least=300 | 1.446 (0.38) [1.05, 1.87] | 1.220 | 1.97 (1.78) | 2.3 | 1.672 | 7.3 | 1.25 |
| downAt=1 least=300 reuse | 1.449 (0.41) [1.05, 1.87] | 1.233 | 1.88 (1.73) | 2.2 | 1.664 | 7.3 | 1.23 |
| downAt=1 upRest=120 least=300 | 1.505 (0.36) [1.09, 1.87] | 1.260 | 2.13 (1.92) | 2.5 | 1.751 | 8.6 | 1.27 |
| downAhead=10 | 1.715 (0.26) [1.26, 2.00] | 1.520 | 1.73 (1.65) | 2.1 | 1.908 | 3.8 | 1.06 |
| downAt=1 least=300 downAhead=10 | 1.735 (0.24) [1.38, 2.00] | 1.553 | 1.62 (1.62) | 2.0 | 1.917 | 3.2 | 1.07 |

**D**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 0.738 (0.03) [0.71, 0.77] | 0.682 | 0.50 (0.10) | 1.5 | 0.794 | 1.9 | 1.02 |
| reuse | 0.738 (0.03) [0.71, 0.77] | 0.682 | 0.50 (0.10) | 1.5 | 0.794 | 1.9 | 1.02 |
| downAt=1 least=300 | 0.739 (0.03) [0.71, 0.77] | 0.684 | 0.50 (0.10) | 1.5 | 0.795 | 1.9 | 1.02 |
| downAt=1 least=300 reuse | 0.739 (0.03) [0.71, 0.77] | 0.684 | 0.50 (0.10) | 1.5 | 0.795 | 1.9 | 1.02 |
| downAt=1 upRest=120 least=300 | 0.739 (0.03) [0.71, 0.77] | 0.684 | 0.50 (0.10) | 1.5 | 0.795 | 1.9 | 1.02 |
| downAhead=10 | 0.738 (0.03) [0.71, 0.77] | 0.682 | 0.50 (0.10) | 1.5 | 0.794 | 1.9 | 1.02 |
| downAt=1 least=300 downAhead=10 | 0.739 (0.03) [0.71, 0.77] | 0.684 | 0.50 (0.10) | 1.5 | 0.795 | 1.9 | 1.02 |

**E**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| reuse | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| downAt=1 least=300 | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| downAt=1 least=300 reuse | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| downAt=1 upRest=120 least=300 | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| downAhead=10 | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |
| downAt=1 least=300 downAhead=10 | 2.012 (0.00) [2.01, 2.01] | 2.009 | 0.03 (0.01) | 0.0 | 2.015 | 0.0 | 1.00 |

**F**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 0.626 (0.19) [0.37, 0.83] | 0.361 | 2.35 (1.10) | 1.8 | 0.889 | 6.7 | 1.26 |
| reuse | 0.652 (0.17) [0.46, 0.84] | 0.417 | 2.08 (0.98) | 1.7 | 0.885 | 6.8 | 1.19 |
| downAt=1 least=300 | 0.743 (0.18) [0.52, 0.96] | 0.518 | 2.01 (1.06) | 1.8 | 0.966 | 4.9 | 1.17 |
| downAt=1 least=300 reuse | 0.747 (0.18) [0.53, 0.96] | 0.532 | 1.92 (1.02) | 1.8 | 0.961 | 4.8 | 1.15 |
| downAt=1 upRest=120 least=300 | 0.745 (0.18) [0.52, 0.96] | 0.520 | 2.01 (1.05) | 1.8 | 0.969 | 4.9 | 1.17 |
| downAhead=10 | 0.826 (0.21) [0.56, 1.09] | 0.610 | 1.94 (1.11) | 1.8 | 1.042 | 4.2 | 1.11 |
| downAt=1 least=300 downAhead=10 | 0.839 (0.20) [0.60, 1.09] | 0.620 | 1.96 (1.06) | 1.8 | 1.056 | 3.9 | 1.10 |

**F2**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | -0.136 (0.12) [-0.31, -0.03] | -0.351 | 1.93 (0.81) | 2.4 | 0.078 | 4.1 | 1.13 |
| reuse | -0.127 (0.12) [-0.31, -0.02] | -0.334 | 1.87 (0.77) | 2.4 | 0.080 | 4.1 | 1.09 |
| downAt=1 least=300 | -0.098 (0.14) [-0.29, 0.02] | -0.318 | 1.97 (0.93) | 2.5 | 0.121 | 4.0 | 1.12 |
| downAt=1 least=300 reuse | -0.090 (0.14) [-0.29, 0.06] | -0.300 | 1.89 (0.84) | 2.4 | 0.119 | 3.9 | 1.10 |
| downAt=1 upRest=120 least=300 | -0.098 (0.14) [-0.29, 0.02] | -0.318 | 1.97 (0.93) | 2.5 | 0.121 | 4.0 | 1.12 |
| downAhead=10 | -0.059 (0.17) [-0.27, 0.19] | -0.274 | 1.94 (0.89) | 2.5 | 0.155 | 3.4 | 1.07 |
| downAt=1 least=300 downAhead=10 | -0.055 (0.17) [-0.28, 0.19] | -0.274 | 1.97 (0.94) | 2.5 | 0.163 | 3.4 | 1.07 |

**A2**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 1.802 (0.23) [1.51, 2.01] | 1.741 | 0.51 (0.46) | 1.1 | 1.862 | 5.6 | 1.17 |
| reuse | 1.802 (0.23) [1.51, 2.01] | 1.742 | 0.50 (0.47) | 1.0 | 1.860 | 5.6 | 1.15 |
| downAt=1 least=300 | 1.900 (0.16) [1.73, 2.01] | 1.858 | 0.36 (0.37) | 0.9 | 1.941 | 2.6 | 1.07 |
| downAt=1 least=300 reuse | 1.898 (0.17) [1.73, 2.01] | 1.856 | 0.36 (0.37) | 0.9 | 1.939 | 2.6 | 1.07 |
| downAt=1 upRest=120 least=300 | 1.908 (0.13) [1.73, 2.01] | 1.866 | 0.37 (0.38) | 1.0 | 1.951 | 2.7 | 1.08 |
| downAhead=10 | 1.938 (0.10) [1.78, 2.01] | 1.902 | 0.31 (0.36) | 0.9 | 1.973 | 1.8 | 1.02 |
| downAt=1 least=300 downAhead=10 | 1.950 (0.09) [1.82, 2.01] | 1.916 | 0.30 (0.35) | 0.9 | 1.983 | 1.3 | 1.02 |

**A3**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 1.459 (0.36) [0.98, 1.95] | 1.332 | 1.06 (0.60) | 2.6 | 1.584 | 10.3 | 1.38 |
| reuse | 1.472 (0.35) [1.07, 1.95] | 1.348 | 1.04 (0.55) | 2.4 | 1.595 | 10.5 | 1.31 |
| downAt=1 least=300 | 1.705 (0.28) [1.36, 1.98] | 1.620 | 0.73 (0.44) | 2.0 | 1.790 | 5.9 | 1.22 |
| downAt=1 least=300 reuse | 1.704 (0.27) [1.36, 1.98] | 1.618 | 0.74 (0.45) | 1.9 | 1.790 | 6.1 | 1.20 |
| downAt=1 upRest=120 least=300 | 1.750 (0.21) [1.45, 1.98] | 1.657 | 0.79 (0.50) | 2.2 | 1.842 | 6.5 | 1.21 |
| downAhead=10 | 1.869 (0.13) [1.67, 2.01] | 1.804 | 0.58 (0.41) | 1.8 | 1.933 | 3.1 | 1.05 |
| downAt=1 least=300 downAhead=10 | 1.867 (0.18) [1.69, 2.01] | 1.802 | 0.58 (0.44) | 1.9 | 1.932 | 2.7 | 1.07 |

**B2**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | -0.313 (0.55) [-1.04, 0.32] | -1.279 | 7.97 (4.16) | 8.0 | 0.652 | 17.0 | 1.58 |
| reuse | -0.280 (0.54) [-1.05, 0.39] | -1.221 | 7.76 (4.29) | 7.4 | 0.658 | 16.6 | 1.46 |
| downAt=1 least=300 | -0.231 (0.61) [-1.01, 0.40] | -1.214 | 8.09 (4.50) | 8.2 | 0.752 | 14.7 | 1.57 |
| downAt=1 least=300 reuse | -0.175 (0.52) [-0.79, 0.42] | -1.108 | 7.75 (3.99) | 7.3 | 0.758 | 14.8 | 1.49 |
| downAt=1 upRest=120 least=300 | -0.354 (0.65) [-1.21, 0.41] | -1.585 | 9.93 (4.73) | 9.5 | 0.875 | 19.6 | 1.70 |
| downAhead=10 | -0.010 (0.70) [-0.84, 0.79] | -1.094 | 8.87 (4.73) | 8.4 | 1.071 | 12.5 | 1.28 |
| downAt=1 least=300 downAhead=10 | 0.090 (0.66) [-0.77, 0.98] | -0.928 | 8.40 (4.46) | 8.7 | 1.107 | 11.5 | 1.29 |

**D2**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| today | 1.038 (0.14) [0.85, 1.19] | 0.972 | 0.55 (0.12) | 1.1 | 1.102 | 6.5 | 1.28 |
| reuse | 1.034 (0.14) [0.85, 1.19] | 0.969 | 0.54 (0.12) | 1.1 | 1.097 | 6.3 | 1.24 |
| downAt=1 least=300 | 1.244 (0.14) [1.10, 1.44] | 1.200 | 0.38 (0.08) | 1.1 | 1.288 | 2.9 | 1.09 |
| downAt=1 least=300 reuse | 1.244 (0.14) [1.10, 1.44] | 1.200 | 0.38 (0.08) | 1.1 | 1.288 | 2.9 | 1.09 |
| downAt=1 upRest=120 least=300 | 1.244 (0.14) [1.10, 1.44] | 1.200 | 0.38 (0.08) | 1.1 | 1.288 | 2.9 | 1.09 |
| downAhead=10 | 1.247 (0.14) [1.05, 1.44] | 1.202 | 0.39 (0.07) | 1.1 | 1.291 | 3.1 | 1.08 |
| downAt=1 least=300 downAhead=10 | 1.247 (0.14) [1.10, 1.45] | 1.203 | 0.38 (0.08) | 1.1 | 1.291 | 2.9 | 1.08 |

**F (long-profile runs)**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| least=600 most=1200 linkRule | 0.536 (0.23) [0.21, 0.75] | 0.422 | 1.04 (0.77) | 0.1 | 0.649 | 1.3 | 1.04 |
| least=600 most=1200 reuse linkRule | 0.536 (0.23) [0.21, 0.75] | 0.422 | 1.04 (0.77) | 0.1 | 0.649 | 1.3 | 1.04 |
| least=600 most=1200 | 0.636 (0.18) [0.41, 0.83] | 0.390 | 2.18 (1.07) | 1.8 | 0.880 | 6.3 | 1.23 |
| downAt=1 least=600 most=1200 | 0.742 (0.18) [0.51, 0.97] | 0.521 | 1.97 (1.06) | 1.7 | 0.961 | 4.7 | 1.16 |
| downAt=1 least=600 most=1200 reuse | 0.742 (0.18) [0.53, 0.97] | 0.526 | 1.93 (1.06) | 1.7 | 0.957 | 4.6 | 1.15 |
| downAt=1 least=600 most=1200 downAhead=10 | 0.837 (0.19) [0.60, 1.09] | 0.621 | 1.94 (1.07) | 1.8 | 1.053 | 3.8 | 1.09 |
| today | 0.626 (0.19) [0.37, 0.83] | 0.361 | 2.35 (1.10) | 1.8 | 0.889 | 6.7 | 1.26 |

**F2 (long-profile runs)**

| config | score: mean (sd) [p10, p90] | strict | stall % (sd) | stalls/h | log-util | changes/h | waste |
|---|---|---|---|---|---|---|---|
| least=600 most=1200 linkRule | -0.096 (0.08) [-0.20, -0.04] | -0.195 | 0.92 (0.71) | 0.2 | 0.003 | 0.0 | 1.00 |
| least=600 most=1200 reuse linkRule | -0.096 (0.08) [-0.20, -0.04] | -0.195 | 0.92 (0.71) | 0.2 | 0.003 | 0.0 | 1.00 |
| least=600 most=1200 | -0.138 (0.11) [-0.31, -0.03] | -0.353 | 1.93 (0.85) | 2.5 | 0.077 | 4.2 | 1.13 |
| downAt=1 least=600 most=1200 | -0.100 (0.14) [-0.29, 0.02] | -0.316 | 1.94 (0.94) | 2.4 | 0.115 | 3.8 | 1.12 |
| downAt=1 least=600 most=1200 reuse | -0.092 (0.14) [-0.29, 0.03] | -0.299 | 1.87 (0.85) | 2.4 | 0.116 | 3.8 | 1.10 |
| downAt=1 least=600 most=1200 downAhead=10 | -0.057 (0.17) [-0.28, 0.15] | -0.273 | 1.95 (0.96) | 2.5 | 0.160 | 3.4 | 1.07 |
| today | -0.136 (0.12) [-0.31, -0.03] | -0.351 | 1.93 (0.81) | 2.4 | 0.078 | 4.1 | 1.13 |

## What was applied (2026-12-10, after a second run by the reviewer)

The configurations actually considered were run again on the fresh seeds
(101-160), with "reuse" on, since the byte store is in the app
(`sweep.dart validate|alt|air`):

| vs today | A | B | C | B2 | F | F2 | D, E |
|---|---|---|---|---|---|---|---|
| downAhead=30 | +0.459±0.043 | +0.455±0.037 | +0.429±0.052 | +0.354±0.054 | +0.186±0.019 | +0.073±0.013 | 0 |
| downAhead=30, upRest=300 (on top of the row above) | +0.038±0.013 | +0.034±0.023 | +0.011±0.016 | +0.009±0.034 (strict -0.061±0.061) | - | - | 0 |
| downAhead=30, upRest=120 (on top of the first row) | +0.053±0.017 | +0.098±0.027 | +0.049±0.017 | **-0.109±0.059 (strict -0.335±0.107)** | - | - | 0 |

- Finding 0 is built: `RipperQualityWatch.downAhead`, told the buffer by
  the app in the mode (`FlightMode.downAhead`). **30 s**, not the 10 s
  that scored best: a change of quality on a train is not the instant,
  one-second thing it is here (no delay to first byte on trains in the
  model, and a change may fall into a handover's outage), and 30 s has
  most of the gain (the first row against +0.51 to +0.57 for 10 s).
- `upRest` **5 min** in the mode, not 2: with 30 s of guard, 2 min loses
  on B2 beyond noise (the claim above that the guard makes it safe held
  on the tuning seeds with 10 s, not here). 5 min is a small gain on A
  and within noise elsewhere.
- Not applied: `downAt` 1.0 and least ahead 300. With the guard in place
  their gain is within noise, and 300 s ahead is megabytes a viewer who
  leaves a video early pays for.
- The long profile: nothing.
