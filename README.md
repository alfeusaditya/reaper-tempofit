# TempoFit — snap a free-tempo draft to the REAPER grid

![TempoFit: before / after and pipeline](images/tempofit.svg)

A single-file **REAPER ReaScript (Lua)** for a draft recorded **without a metronome**.
It finds the nearest whole-number tempo, sets it in the project and lines up your
audio with the grid using stretch markers.
Rate changes stay **gradual**: one segment is never ×1.10 and the next ×0.90.

## What it does

1. **Detects transients** in the selected audio item (log-energy flux, adaptive threshold).
2. **Estimates a whole-number BPM** (no decimals), or uses the BPM you type in.
3. **Beat-tracks the entire item** with dynamic programming (Ellis-style) on a 1/8 grid.
   The player's tempo may drift, but every change is penalised. Tracking at 1/8 keeps the phase
   continuous, so it cannot flip half a beat onto the off-beats.
4. **Beat 1 = the earliest of the loudest hits**: the first transient at ≥ 80 % of the loudest peak.
   Anything before it is treated as a pickup.
5. **Places stretch markers only on strong beats** (4/4: beats 1 & 3 · 3/4: beat 1 · 12/8: beats 1 & 7)
   and snaps them to the grid. Notes on 1/8 and 1/16 in between move proportionally, so the groove survives.
6. **Hard rate limit:** each segment's playback rate may differ from the previous one by at most
   *N* % (default 3 %). Any remaining offset is caught up over the following segments.

The project gets a tempo/time-signature marker at 0. The item is moved so that beat 1 sits on a bar line.
Undo restores everything in one step.

## Install

1. Download [`TempoFit.lua`](TempoFit.lua).
2. REAPER → **Actions → Show action list → New action → Load ReaScript…** → pick the file.
3. Optional: assign a shortcut or toolbar button.

## Usage

Select **one audio item** (playrate 1.0), run **TempoFit**, fill in the dialog (labels are in Indonesian):

| Field | Default | Meaning |
|---|---|---|
| BPM (0 = auto) | `0` | Type the tempo if you know it. Accuracy is best then. `0` = auto-detect. |
| Time signature | `4/4` | `4/4`, `3/4`, `6/8`, `12/8`, … decides which beats get markers |
| Max stretch % | `20` | Largest allowed speed-up/slow-down of any segment |
| Max rate change between segments % | `3` | How "gradual" the tempo following is |
| Sensitivity | `1.5` | Transient threshold. Lower = more transients |

A summary (BPM, beat-1 time, number of markers, rate range) is printed to the REAPER console.

The project must not contain tempo markers other than one at time 0.

## How well does it work?

Tested on a real 3½-minute draft against the **author's own hand-corrected version at 67 BPM**
(80 manually split and re-timed pieces):

| BPM used | Hand-corrected points matched within 1/32 beat | Max rate jump |
|---|---|---|
| **67 (typed in)** | **65 / 78** | 3.0 % |
| 68 (auto-detected) | 42 / 78 | 3.0 % |

## Self-test

The pure logic (BPM, beat tracking, beat 1, rate limit) runs outside REAPER:

```bash
lua TempoFit.lua
```

It builds a synthetic 4/4 recording: a quiet pickup, a loud beat 1, 1/8 notes, ±8 ms jitter and a 4 % slow-down.
It then checks the BPM, beat 1, that markers continue to the end, and that no rate jumps more than 3 %.

## Limitations

- Auto BPM can land 1 BPM off, or on double/half tempo. Typing the BPM is the most reliable option.
- Beat tracking can still slip on very sparse or very syncopated passages.
- One item at a time, playrate must be 1.0.

---

## Kesimpulan (Bahasa Indonesia)

TempoFit membuat rekaman draft tanpa metronome jadi on-tempo di REAPER, dalam satu klik:

- **Tempo bulat** (tanpa desimal). Bisa diisi manual (paling akurat) atau dideteksi otomatis.
- **Ketukan 1** diambil dari transient paling awal yang paling keras.
- **Stretch marker hanya di ketukan kuat** (4/4: ketukan 1 & 3, 3/4: ketukan 1). Not 1/8 dan 1/16 di antaranya ikut bergeser proporsional, jadi groove tetap terasa.
- **Perubahan rate selalu bertahap.** Dua potongan yang bersebelahan rate-nya berbeda maksimal 3%, tidak pernah lompat dari ×1.1 ke ×0.9.
- **Bekerja sampai akhir audio**, karena beat tracking dilakukan untuk seluruh lagu sekaligus.

Diuji pada draft asli 3,5 menit. Dengan BPM 67, 65 dari 78 titik koreksi manual cocok dalam 1/32 ketukan.
Kalau Anda tahu tempo lagunya, isi BPM di dialog supaya hasilnya paling akurat.
