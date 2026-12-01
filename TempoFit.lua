-- TempoFit.lua — buat draft audio tanpa metronome jadi on-tempo.
-- Pilih 1 item audio, jalankan. Script:
--   1) deteksi transient, 2) tebak BPM bulat terdekat, 3) set tempo + birama project,
--   4) beat tracking sepanjang audio (tempo pemain boleh berubah, tapi hanya pelan-pelan),
--   5) ketukan 1 = transient paling awal yang paling keras,
--   6) stretch marker di ketukan kuat (4/4: ketukan 1 & 3, 3/4: ketukan 1), di-snap ke grid.
-- Transient 1/8 & 1/16 di antaranya ikut bergeser proporsional.

---------------------------------------------------------------- logika murni (bisa dites tanpa REAPER)

-- Tebak tempo (BPM bulat): jarak antar-onset dinilai di grid 1/8; kelipatan genap (ketukan)
-- bernilai lebih. Prior di ~70 BPM karena draft tanpa metronome biasanya lambat-sedang.
-- shortcut: tempo 2x/0,5x dan selisih 1 BPM tetap bisa salah; isi BPM manual kalau tahu.
local function estimate_bpm(onsets)
  local best, best_score = nil, -1
  for bpm = 55, 150 do
    local tick = 30 / bpm
    local score = 0
    for i = 1, #onsets do
      for j = i + 1, #onsets do
        local d = onsets[j] - onsets[i]
        if d > 2.5 then break end
        local q = math.floor(d / tick + 0.5)
        score = score + ((q % 2 == 0) and 1 or 0.5) * math.exp(-((d - q * tick) / 0.02) ^ 2)
      end
    end
    score = score * math.exp(-(math.log(bpm / 70) / 0.6) ^ 2)
    if score > best_score then best, best_score = bpm, score end
  end
  return best
end

-- BPM bulat dari rata-rata jarak tick (1/8) hasil beat tracking, dalam rentang yang ada transient-nya.
local function refine_bpm(ticks, onsets)
  local a, b
  for _, t in ipairs(ticks) do
    if t >= onsets[1] - 0.05 and not a then a = t end
    if t <= onsets[#onsets] + 0.05 then b = t end
  end
  local n = 0
  for _, t in ipairs(ticks) do if t >= a and t <= b then n = n + 1 end end
  return math.floor(30 * (n - 1) / (b - a) + 0.5)
end

-- Panjang birama (dalam ketukan 1/4) dan ketukan kuat (hanya yang jatuh di ketukan 1/4 bulat).
local function meter(num, den)
  local bar = num * 4 / den
  local strong = { [0] = true }
  if num == 4 and den == 4 then strong[2] = true
  elseif num == 12 and den == 8 then strong[3] = true end
  return bar, strong
end

-- Envelope onset: kenaikan log-energy per frame.
local function onset_env(mono, hop)
  local env = {}
  for f = 0, math.floor(#mono / hop) - 2 do
    local e = 1e-9
    for k = 1, hop * 2 do local s = mono[f * hop + k] or 0; e = e + s * s end
    env[#env + 1] = math.log(e)
  end
  -- frame pertama dibanding level paling sunyi, supaya transient di awal item tetap terdeteksi
  local quiet = math.huge
  for i = 1, #env do quiet = math.min(quiet, env[i]) end
  local flux = { math.max(0, (env[1] or quiet) - quiet) }
  for i = 2, #env do flux[i] = math.max(0, env[i] - env[i - 1]) end
  return flux
end

-- Puncak envelope = transient; juga ukur puncak amplitudo 50 ms setelahnya.
local function detect_onsets(flux, mono, sr, hop, sens)
  local onsets, peaks, last, W = {}, {}, -1, 20
  for i = 1, #flux - 1 do
    local sum, n = 0, 0
    for k = math.max(1, i - W), math.min(#flux, i + W) do sum = sum + flux[k]; n = n + 1 end
    local t = (i - 1) * hop / sr
    if flux[i] > sum / n * sens + 0.3 and flux[i] >= (flux[i - 1] or 0) and flux[i] >= flux[i + 1] and t - last > 0.06 then
      onsets[#onsets + 1] = t; last = t
      local pk = 0
      for s = (i - 1) * hop + 1, math.min(#mono, (i - 1) * hop + math.floor(0.05 * sr)) do
        pk = math.max(pk, math.abs(mono[s]))
      end
      peaks[#peaks + 1] = pk
    end
  end
  return onsets, peaks
end

-- Ketukan 1 = transient paling awal yang paling keras:
-- onset pertama yang puncaknya >= 80% dari puncak terkeras di item.
local function find_downbeat_index(peaks)
  local loudest = 0
  for _, p in ipairs(peaks) do loudest = math.max(loudest, p) end
  for i, p in ipairs(peaks) do
    if p >= 0.8 * loudest then return i end
  end
end

-- Beat tracking (dynamic programming, gaya Ellis 2007): pilih deret ketukan yang
-- jatuh di transient sebanyak mungkin, dengan penalti kalau jarak antar-ketukan
-- berubah dari periode BPM. Jarak antar-ketukan dibatasi keras oleh max_stretch.
local function beat_track(flux, sr, hop, bpm, max_stretch, tight)
  local n = #flux
  local mean, sq = 0, 0
  for i = 1, n do mean = mean + flux[i] end
  mean = mean / n
  for i = 1, n do sq = sq + (flux[i] - mean) ^ 2 end
  local sd = math.sqrt(sq / n) + 1e-9
  local P = 60 / bpm * sr / hop
  local lo, hi = math.floor(P / (1 + max_stretch)), math.ceil(P * (1 + max_stretch))
  local score, back = {}, {}
  for i = 1, n do
    local best, bi = 0, nil
    for tau = i - hi, i - lo do
      if tau >= 1 then
        local v = score[tau] - tight * math.log((i - tau) / P) ^ 2
        if v > best then best, bi = v, tau end
      end
    end
    score[i], back[i] = flux[i] / sd + best, bi
  end
  local i, best = n, -math.huge
  for k = math.max(1, n - hi), n do if score[k] > best then best, i = score[k], k end end
  local rev = {}
  while i do rev[#rev + 1] = (i - 1) * hop / sr; i = back[i] end
  local beats = {}
  for k = #rev, 1, -1 do beats[#beats + 1] = rev[k] end
  -- haluskan: rata-rata bergerak 5 ketukan (deret yang lurus tidak berubah, jitter hilang)
  local sm = {}
  for k = 1, #beats do
    local r = math.min(2, k - 1, #beats - k)
    local s = 0
    for j = k - r, k + r do s = s + beats[j] end
    sm[k] = s / (2 * r + 1)
  end
  return sm
end

-- Anchor = ketukan kuat. ticks = hasil beat_track di level 1/8 (2 tick per ketukan).
-- Posisi sumber = tick halus, atau transient terdekat (<= 40 ms)
-- kalau itu tidak membuat rate lompat melebihi max_delta.
-- Return {src=detik, beat=posisi dalam ketukan 1/4 dari ketukan 1}, dan rate tiap segmen.
local function pick_anchors(ticks, onsets, down_t, bar, strong, bpm, max_delta)
  local beats = ticks
  local j0, bestd = 1, math.huge
  for k, b in ipairs(beats) do
    if math.abs(b - down_t) < bestd then j0, bestd = k, math.abs(b - down_t) end
  end
  local beat = 60 / bpm
  local a, rates, oi = {}, {}, 1
  for k, b in ipairs(beats) do
    local q = (k - j0) / 2
    if strong[q % bar] then
      local src = b
      while oi < #onsets and onsets[oi + 1] <= b do oi = oi + 1 end
      for _, o in ipairs({ onsets[oi], onsets[oi + 1] }) do
        if math.abs(o - b) <= 0.04 and math.abs(o - b) < math.abs(src - b) + 1e-12 then src = o end
      end
      local prev = a[#a]
      if prev then
        local function rate(s) return ((q - prev.beat) * beat) / (s - prev.src) end
        if #rates > 0 and math.abs(rate(src) / rates[#rates] - 1) > max_delta then src = b end
        -- batas keras: rate hanya boleh bergeser max_delta dari potongan sebelumnya;
        -- selisih yang tersisa dikejar pelan-pelan oleh potongan berikutnya
        local r = rate(src)
        if #rates > 0 then
          local pr = rates[#rates]
          r = math.max(pr * (1 - max_delta), math.min(pr * (1 + max_delta), r))
          src = prev.src + (q - prev.beat) * beat / r
        end
        rates[#rates + 1] = r
      end
      a[#a + 1] = { src = src, beat = q }
    end
  end
  return a, rates
end

local lib = { onset_env = onset_env, detect_onsets = detect_onsets, estimate_bpm = estimate_bpm,
  find_downbeat_index = find_downbeat_index, beat_track = beat_track, refine_bpm = refine_bpm, pick_anchors = pick_anchors, meter = meter }

---------------------------------------------------------------- self-test (jalan kalau bukan di REAPER)
if not reaper then
  if TEMPOFIT_LIB then return lib end                    -- dipakai harness uji audio asli
  -- rekaman tiruan 4/4 ~100 BPM: intro pelan 2 ketukan, lalu ketukan 1 keras,
  -- 1/8 di antaranya, tempo melambat 4% bertahap selama 60 detik, jitter ±8 ms
  local sr, hop = 22050, 256
  local mono = {}
  for i = 1, sr * 62 do mono[i] = (math.random() - 0.5) * 0.002 end
  local function click(t, amp)
    local s0 = math.floor(t * sr)
    for k = 1, 600 do
      if mono[s0 + k] then mono[s0 + k] = mono[s0 + k] + amp * math.sin(k * 0.7) * (1 - k / 600) end
    end
  end
  local truth, t, n = {}, 0.3, 0
  while t < 60 do
    local is_down = n >= 2 and (n - 2) % 4 == 0
    click(t + ((n % 3) - 1) * 0.008, n < 2 and 0.3 or (is_down and 0.9 or 0.5))
    local per = 0.6 * (1 + 0.04 * t / 60)
    click(t + per / 2, 0.25)                                -- 1/8
    truth[#truth + 1] = t
    t, n = t + per, n + 1
  end
  local flux = onset_env(mono, hop)
  local onsets, peaks = detect_onsets(flux, mono, sr, hop, 1.5)
  local bpm = estimate_bpm(onsets)
  assert(bpm % 1 == 0 and math.abs(bpm - 98) <= 3, "bpm salah: " .. bpm)
  local d = find_downbeat_index(peaks)
  assert(math.abs(onsets[d] - truth[3]) < 0.03, "ketukan 1 salah: " .. onsets[d])
  local beats = beat_track(flux, sr, hop, bpm * 2, 0.2, 200)
  bpm = refine_bpm(beats, onsets)
  assert(bpm == 98, "bpm akhir: " .. bpm)                 -- tempo rata-rata 0.6 s * 1.02 = 98.0
  local bar, strong = meter(4, 4)
  local a, rates = pick_anchors(beats, onsets, onsets[d], bar, strong, bpm, 0.03)
  -- anchor harus ada sampai akhir audio, tiap 2 ketukan, dan tiap anchor dekat ketukan asli
  assert(a[#a].src > 58, "anchor berhenti di " .. a[#a].src)
  assert(#a >= #truth / 2 - 2, "anchor terlalu sedikit: " .. #a)
  for _, x in ipairs(a) do
    if x.src > truth[#truth] + 0.3 then break end          -- ekor sunyi: ketukan hanya diteruskan
    local near = math.huge
    for _, tt in ipairs(truth) do near = math.min(near, math.abs(tt - x.src)) end
    assert(near < 0.03, ("anchor %.2f bukan di ketukan"):format(x.src))
    assert(x.beat % 2 == 0, "anchor bukan ketukan 1/3")
  end
  for i = 2, #rates do
    assert(math.abs(rates[i] / rates[i - 1] - 1) <= 0.03 + 1e-9, "rate lompat")
  end
  print(("self-test OK — %d BPM, %d anchor sampai %.1f s, rate %.3f..%.3f")
    :format(bpm, #a, a[#a].src, rates[1], rates[#rates]))
  return
end

---------------------------------------------------------------- REAPER
local item = reaper.GetSelectedMediaItem(0, 0)
local take = item and reaper.GetActiveTake(item)
if not take or reaper.TakeIsMIDI(take) then
  return reaper.MB("Pilih satu item audio dulu.", "TempoFit", 0)
end
if reaper.GetMediaItemTakeInfo_Value(take, "D_PLAYRATE") ~= 1 then
  return reaper.MB("Playrate item harus 1.0.", "TempoFit", 0)
end

local ok, csv = reaper.GetUserInputs("TempoFit", 5,
  "BPM (0 = otomatis),Birama (4/4 3/4 12/8),Max stretch %,Max beda rate antar potongan %,Sensitivitas (kecil=lebih banyak)",
  "0,4/4,20,3,1.5")
if not ok then return end
local f = {}
for v in csv:gmatch("[^,]+") do f[#f + 1] = v end
local guess, maxs, maxd, sens = tonumber(f[1]), tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
local num, den = (f[2] or ""):match("^%s*(%d+)%s*/%s*(%d+)%s*$")
num, den = tonumber(num), tonumber(den)
if not (guess and maxs and maxd and sens and num and den)
  or guess < 0 or maxs <= 0 or maxd <= 0 or num < 1 or (den ~= 4 and den ~= 8) then
  return reaper.MB("Input tidak valid.", "TempoFit", 0)
end

-- tempo marker lain akan membuat grid tidak sama dengan BPM hasil deteksi
local n_markers = reaper.CountTempoTimeSigMarkers(0)
if n_markers > 1 or (n_markers == 1 and select(3, reaper.GetTempoTimeSigMarker(0, 0)) > 0) then
  return reaper.MB("Project punya tempo marker selain di awal; hapus dulu.", "TempoFit", 0)
end

-- baca audio (mono) lewat audio accessor
local item_pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
local item_len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
local sr, hop = 22050, 256
local acc = reaper.CreateTakeAudioAccessor(take)
local nch = reaper.GetMediaSourceNumChannels(reaper.GetMediaItemTake_Source(take))
local mono, block = {}, 8192
local buf = reaper.new_array(block * nch)
local total = math.floor(item_len * sr)
for start = 0, total - 1, block do
  local n = math.min(block, total - start)
  buf.clear()
  reaper.GetAudioAccessorSamples(acc, sr, nch, start / sr, n, buf)
  local t = buf.table()
  for k = 0, n - 1 do
    local s = 0
    for c = 1, nch do s = s + t[k * nch + c] end
    mono[start + k + 1] = s / nch
  end
end
reaper.DestroyAudioAccessor(acc)

local flux = onset_env(mono, hop)
local onsets, peaks = detect_onsets(flux, mono, sr, hop, sens)
if #onsets < 4 then return reaper.MB("Transient terlalu sedikit (" .. #onsets .. ").", "TempoFit", 0) end

local bpm = guess > 0 and math.floor(guess + 0.5) or estimate_bpm(onsets)
local bar, strong = meter(num, den)
local down_t = onsets[find_downbeat_index(peaks)]
-- tracking di level 1/8: grid kontinu tidak bisa pindah fase setengah ketukan
local beats = beat_track(flux, sr, hop, bpm * 2, maxs / 100, 200)
if guess == 0 then bpm = refine_bpm(beats, onsets) end
local anchors, rates = pick_anchors(beats, onsets, down_t, bar, strong, bpm, maxd / 100)
if #anchors < 2 then
  return reaper.MB(("Ketukan kuat tidak ditemukan (BPM %d). Coba isi BPM kira-kira / ubah birama."):format(bpm), "TempoFit", 0)
end

reaper.Undo_BeginBlock()
reaper.SetTempoTimeSigMarker(0, n_markers == 1 and 0 or -1, 0, -1, -1, bpm, num, den, false)
reaper.UpdateTimeline()

-- ketukan 1 ke garis birama terdekat; anchor sebelum itu (pickup) ikut di birama sebelumnya
local a1 = anchors[1]
local t_qn = reaper.TimeMap2_timeToQN(0, item_pos + down_t)
local qn0 = math.floor(t_qn / bar + 0.5) * bar            -- QN untuk ketukan 1
local function item_start(q) return reaper.TimeMap2_QNToTime(0, q + a1.beat) - a1.src end
while item_start(qn0) < 0 do qn0 = qn0 + bar end          -- jangan sampai item ke waktu negatif
local new_pos = item_start(qn0)
reaper.SetMediaItemInfo_Value(item, "D_POSITION", new_pos)

local offs = reaper.GetMediaItemTakeInfo_Value(take, "D_STARTOFFS")
reaper.DeleteTakeStretchMarkers(take, 0, reaper.GetTakeNumStretchMarkers(take))
local last_pos
for _, a in ipairs(anchors) do
  last_pos = reaper.TimeMap2_QNToTime(0, qn0 + a.beat) - new_pos
  reaper.SetTakeStretchMarker(take, -1, last_pos, offs + a.src)
end
-- panjang item ikut supaya ekor tidak terpotong
reaper.SetMediaItemInfo_Value(item, "D_LENGTH", last_pos + (item_len - anchors[#anchors].src))
reaper.UpdateArrange()
reaper.Undo_EndBlock(("TempoFit %d BPM %d/%d"):format(bpm, num, den), -1)

local rmin, rmax = math.huge, 0
for _, r in ipairs(rates) do rmin, rmax = math.min(rmin, r), math.max(rmax, r) end
reaper.ShowConsoleMsg(("TempoFit: %d BPM %d/%d, ketukan 1 di %.2f s, %d stretch marker sampai %.1f s, rate %.3f..%.3f\n")
  :format(bpm, num, den, down_t, #anchors, anchors[#anchors].src, rmin, rmax))
