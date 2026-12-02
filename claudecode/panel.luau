--!nonstrict
-- Claude Code Usage — click panel, two accounts side by side.
--
-- Left column: the left_profile setting (default "default", Pro 1); right column:
-- right_profile (default "pro2", Pro 2). Each column shows one liquid gauge per rate
-- window, the account's tokens / cost and a compact 7-day chart. Session logs
-- synced from other machines are added to the column whose profile has the same
-- account uuid; the strip at the bottom lists them per machine.
--
-- The liquid gauges port frostalia's NLiquidBattery (Widgets/NLiquidBattery.qml and
-- Helpers/BatteryLiquid.js, https://github.com/luniiya/frostalia, GPL-3.0): two
-- sine waves sliding opposite ways inside a capsule, bubbles rising with a wobble.
-- Noctalia has no vector primitive, so each frame is an SVG (rasterized by librsvg)
-- written to the runtime dir; two files per gauge alternate so the image reloads.
--
--   panel.render(tree) / panel.close()
--   panel.setNeedsFrameTick(b)   onFrameTick(deltaMs) every frame while true

-- Column title: the left_label / right_label setting, or "Pro 1" / "Pro 2".
local function accountTitle(index)
  local v = noctalia.getConfig(index == 1 and "left_label" or "right_label")
  if type(v) == "string" then
    v = v:gsub("^%s+", ""):gsub("%s+$", "")
    if v ~= "" then
      return v
    end
  end
  return noctalia.tr("account_title", { n = index })
end

local shared = require("./shared.luau")
local ring = require("./ring.luau")
local formatTokens, formatCost = shared.formatTokens, shared.formatCost
local paceLabel, paceColor = shared.paceLabel, shared.paceColor
local round = shared.round

local ACCENT = "primary"
local FRAME_MS = 16 -- ~60 fps redraw while open, like the native QML animation
local COLUMN_W = 276 -- two equal columns in the 600 px panel
local TAU = math.pi * 2

local usage = noctalia.state.get("usage")
local status = noctalia.state.get("status")

local isOpen = false
local hovered = nil -- { side = "left"|"right", day = 1..7 } while over a daily bar
local clock = 0 -- ms since the panel opened
local sinceDraw = 0
-- Every frame is written under a new file name. Since Noctalia 5.6.0-r6532
-- (texture sharing, 28/11/2026) a texture is shared by path, so the two
-- alternating names used before kept showing the first frames loaded: the
-- liquid stayed empty and the bubbles froze. Old frames are deleted.
local frameSeq = 0
local KEEP_FRAMES = 30 -- ~0.5 s: never delete a frame the async decoder may still read
local gauges = {} -- per-gauge animation state, keyed "<side>:<window id>"
local outDir = nil

-- The tree is rebuilt only when what it shows changes (data, hover, the minute,
-- settings). Between those, each frame swaps just the gauge images into the cached
-- tree: rebuilding every label at frame rate cost several times the gauges.
local cached = { key = nil, root = nil, slots = {} }
local buildSlots = nil

-- ── liquid geometry (BatteryLiquid.js) ──────────────────────────────────────

local FULL_THRESHOLD = 95

local function fillFraction(percent)
  percent = tonumber(percent)
  if not percent then return 0 end
  if percent >= FULL_THRESHOLD then return 1 end
  return math.max(0, math.min(1, percent / 100))
end

local function waveAmplitude(w, h) return math.max(1.2, math.min(w, h) * 0.055) end
local function waveItemHeight(h, a) return h + 3 * a end
local function waveItemY(fraction, h, a)
  local surface = (h + 2 * a) * (1 - fraction) - a
  return surface - a
end

local function num(v) return string.format("%.2f", v) end

-- Closed sine polygon over `periods` wavelengths, then down and back along the bottom.
local function wavePath(wavelength, periods, a, itemHeight, phase)
  local steps = 16 * periods
  local parts = {}
  for i = 0, steps do
    local x = wavelength * periods * i / steps
    local y = a + a * math.sin(TAU * x / wavelength + phase)
    table.insert(parts, `{i == 0 and "M" or "L"}{num(x)} {num(y)}`)
  end
  table.insert(parts, `L{num(wavelength * periods)} {num(itemHeight)} L0 {num(itemHeight)} Z`)
  return table.concat(parts, " ")
end

local function bubbleSpec(w, h)
  local size = math.max(1.5, h * (0.09 + math.random() * 0.08))
  local margin = size / 2 + 2
  return {
    size = size,
    x = margin + math.random() * math.max(0, w - 2 * margin),
    wobble = math.random() * math.min(2.5, w * 0.1),
    cycles = 0.5 + math.random() * 1.5,
    duration = 2800 + math.random() * 2400,
    rest = 1500 + math.random() * 4500,
  }
end

local function bubbleOpacity(progress, maxOpacity)
  return math.max(0, math.min(1, progress * 6, (1 - progress) * 4)) * maxOpacity
end

-- ── gauge state + frame ─────────────────────────────────────────────────────

local function gaugeState(key, w, h, fraction)
  local g = gauges[key]
  if not g or g.w ~= w or g.h ~= h then
    local a = waveAmplitude(w, h)
    g = {
      w = w, h = h, a = a, itemHeight = waveItemHeight(h, a),
      shown = 0, from = 0, target = fraction, animT = 0,
      backPath = wavePath(w, 2, a, waveItemHeight(h, a), math.pi / 2),
      frontPath = wavePath(w, 2, a, waveItemHeight(h, a), 0),
      bubbles = {},
    }
    -- Four bubbles, each re-rolled then resting a staggered while before it rises.
    -- They start mid-flight (spread over the rise) so the panel opens already bubbling.
    for i = 0, 3 do
      local spec = bubbleSpec(w, h)
      local t = spec.duration * (i + math.random()) / 4
      table.insert(g.bubbles, { spec = spec, rising = true, t = t, wait = 0, index = i })
    end
    gauges[key] = g
  end
  if g.target ~= fraction then
    g.from, g.target, g.animT = g.shown, fraction, 0
  end
  return g
end

local LEVEL_MS = 500 -- Style.animationSlow (material style token), OutCubic

local function stepGauge(g, dt, bubbling)
  if g.shown ~= g.target then
    g.animT = math.min(LEVEL_MS, g.animT + dt)
    local k = g.animT / LEVEL_MS
    local eased = 1 - (1 - k) ^ 3
    g.shown = g.from + (g.target - g.from) * eased
    if g.animT >= LEVEL_MS then g.shown = g.target end
  end
  for _, b in g.bubbles do
    if not bubbling then
      b.rising, b.t = false, 0
    elseif b.rising then
      b.t += dt
      if b.t >= b.spec.duration * (g.travelScale or 1) then
        b.spec = bubbleSpec(g.w, g.h)
        b.rising, b.t, b.wait = false, 0, b.spec.rest * (0.2 + b.index * 0.3) * (g.travelScale or 1)
      end
    else
      b.wait -= dt
      if b.wait <= 0 then b.rising, b.t = true, 0 end
    end
  end
end

-- Noctalia scales the panel by accessibility.ui_scale; rasterizing at that size keeps
-- the gauge as sharp as frostalia's native drawing instead of upscaling it.
local function uiScale()
  local ok, v = pcall(noctalia.getSetting, "accessibility.ui_scale")
  v = ok and tonumber(v) or nil
  return (v and v > 0) and v or 1
end

local function gaugeSvg(g, liquid, background, charging, bubbling)
  local w, h, a = g.w, g.h, g.a
  local px = uiScale()
  local r = math.min(w, h) / 2
  local levelY = waveItemY(g.shown, h, a)
  local backX = -w + (clock % (charging and 3800 or 7500)) / (charging and 3800 or 7500) * w
  local frontX = -((clock % (charging and 2500 or 5000)) / (charging and 2500 or 5000)) * w

  local parts = {
    `<svg xmlns="http://www.w3.org/2000/svg" width="{num(w * px)}" height="{num(h * px)}" viewBox="0 0 {w} {h}">`,
    `<defs><clipPath id="c"><rect width="{w}" height="{h}" rx="{num(r)}" ry="{num(r)}"/></clipPath></defs>`,
    `<rect width="{w}" height="{h}" rx="{num(r)}" ry="{num(r)}" fill="{background}"/>`,
    `<g clip-path="url(#c)">`,
    `<path transform="translate({num(backX)} {num(levelY)})" d="{g.backPath}" fill="{liquid}" fill-opacity="0.45"/>`,
    `<path transform="translate({num(frontX)} {num(levelY)})" d="{g.frontPath}" fill="{liquid}"/>`,
  }

  if bubbling then
    -- Bubbles rise through the liquid only and pop at its surface: drawn over
    -- the empty part of the capsule they read as stray dots. The trough of the
    -- front wave is the surface they stop at.
    -- Bubbles rise through the liquid only and pop where they meet the front
    -- wave's surface above them: drawn over the empty part of the capsule they
    -- read as stray dots. In shallow liquid (a low level) they shrink to fit its
    -- depth, rise faster, and stay inside the capsule's rounded bottom.
    local depth = h - (levelY + a) -- from the mean surface
    g.travelScale = math.max(0.35, math.min(1, depth / h))
    local cx = w / 2
    for _, b in g.bubbles do
      if b.rising and depth >= 5 then
        local s = b.spec
        local r = math.max(1.2, math.min(s.size / 2, depth * 0.22))
        local start, finish = h - r, levelY + r -- finish: the crests
        local p = math.min(1, b.t / (s.duration * g.travelScale))
        p = 1 - math.cos(p * math.pi / 2) -- Easing.InSine
        local y = start + (finish - start) * p
        -- Half the capsule's width at this height, less the bubble.
        local dy = math.max(0, y - (h - cx))
        local half = math.max(0, math.sqrt(math.max(0, cx * cx - dy * dy)) - r - 1)
        local x = s.x + s.wobble * math.sin(p * TAU * s.cycles)
        x = math.max(cx - half, math.min(cx + half, x))
        local surface = levelY + a + a * math.sin(TAU * (x - frontX) / w)
        -- Fade out over the last bubble diameter below the surface: it pops.
        local pop = math.max(0, math.min(1, (y - surface - r * 0.5) / (2 * r)))
        local op = bubbleOpacity(p, 0.6) * pop
        if op > 0.005 then
          table.insert(parts, `<circle cx="{num(x)}" cy="{num(y)}" r="{num(r)}" fill="#FFFFFF" fill-opacity="{num(op)}"/>`)
        end
      end
    end
  end

  table.insert(parts, `</g></svg>`)
  return table.concat(parts)
end

local function frameDir()
  if outDir then return outDir end
  local run = noctalia.getenv("XDG_RUNTIME_DIR")
  if type(run) == "string" and run ~= "" then
    outDir = run
  else
    outDir = noctalia.pluginDataDir()
  end
  return outDir
end

local function safeKey(key) return (tostring(key):gsub("[^%w_-]", "_")) end

-- Write the gauge's current frame; nil when it cannot be written.
local function gaugeImage(key, w, h, percent, role, charging)
  local dir = frameDir()
  if not dir then return nil end
  local g = gaugeState(key, w, h, fillFraction(percent))
  g.charging = charging
  local liquid = ring.color(role, nil, false)
  local background = ring.color("surface_container_highest", "surface_container", true)
  local name = `tungsten-claudecode-{safeKey(key)}`
  local path = `{dir}/{name}-{frameSeq}.svg`
  local svg = gaugeSvg(g, liquid, background, charging, true)
  if not noctalia.writeFile(path, svg) then
    -- Runtime dir not writable: fall back to the plugin data dir for good.
    local data = noctalia.pluginDataDir()
    if not data or dir == data then return nil end
    outDir = data
    dir = data
    path = `{data}/{name}-{frameSeq}.svg`
    if not noctalia.writeFile(path, svg) then return nil end
  end
  if frameSeq >= KEEP_FRAMES then
    noctalia.removeFile(`{dir}/{name}-{frameSeq - KEEP_FRAMES}.svg`)
  end
  if path ~= g.path then
    g.prevPath, g.path = g.path, path
  end
  -- Double buffer. Since Noctalia 5.6 (async texture cache, 20/11/2026) an image
  -- whose path changes is blank until the new file is decoded, which made the
  -- gauges blink. The lower image holds the previous frame: the upper image
  -- still holds that file, so it comes straight from the cache, and it shows
  -- through while the new frame decodes. The lower image is listed first so it
  -- takes its lease before the upper one lets go of the file.
  return ui.column({ key = `gauge-{key}`, width = w, height = h, gap = 0 }, {
    ui.image({ key = "under", path = g.prevPath or path, width = w, height = h }),
    ui.image({ key = "over", path = path, width = w, height = h, translateY = -h }),
  })
end

-- ── small ui.* helpers ──────────────────────────────────────────────────────

local function muted(text, size)
  return ui.label({ text = text, fontSize = size or 12, color = "on_surface_variant" })
end

local function card(children, extra)
  local props = { gap = 10, padding = 14, fill = "surface_container/0.45", radius = 12, align = "stretch" }
  for k, v in extra or {} do props[k] = v end
  return ui.column(props, children)
end

local function header()
  local loading = type(status) == "table" and status.state == "loading"
  return ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "robot", size = 22, color = ACCENT }),
    ui.label({ text = noctalia.tr("title"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    ui.button({
      glyph = loading and "loader-2" or "refresh", variant = "ghost", controlSize = "sm",
      tooltip = noctalia.tr(loading and "refreshing" or "refresh"), enabled = not loading,
      onClick = shared.requestRefresh,
    }),
    ui.button({
      glyph = "settings", variant = "ghost", controlSize = "sm",
      tooltip = noctalia.tr("settings_tooltip"),
      onClick = function() noctalia.openSettings() end,
    }),
    ui.button({
      glyph = "x", variant = "ghost", controlSize = "sm",
      tooltip = noctalia.tr("close"),
      onClick = function() panel.close() end,
    }),
  })
end

-- ── one account column ──────────────────────────────────────────────────────

local function shortLabel(w)
  if type(w.model) == "string" and w.model ~= "" then return shared.shortModelName(w.model) end
  if w.kind == "session" then return noctalia.tr("gauge.session") end
  return noctalia.tr("gauge.week")
end

-- "17:00", or "Fri 09:00" a day or more out, with the plugin's English day names.
local function resetAt(iso)
  local epoch = shared.resetEpoch(iso)
  if not epoch then return nil end
  local hm = os.date("%H:%M", epoch)
  if epoch - os.time() < 86400 then return hm end
  local labels = {}
  for d in (noctalia.tr("days")):gmatch("[^,]+") do table.insert(labels, d) end
  local wday = tonumber(os.date("%w", epoch)) -- 0 = Sunday
  local day = labels[wday == 0 and 7 or wday]
  return day and `{day} {hm}` or hm
end

local function gaugeBlock(side, w, big, charging)
  local role = paceColor(w.status, ACCENT)
  local gw, gh = big and 88 or 52, big and 136 or 100
  local slot = { key = `{side}:{w.id}`, w = gw, h = gh, percent = w.percent, role = role, charging = charging }
  local img = gaugeImage(slot.key, gw, gh, w.percent, role, charging)
      or ui.progress({ progress = fillFraction(w.percent), fill = role, width = gw, height = 8 })

  local rows = {
    img,
    ui.label({ text = w.stale and "—" or `{round(w.percent)}%`, fontSize = big and 20 or 15, fontWeight = "bold", color = role }),
    muted(shortLabel(w), 11),
  }
  if w.stale then table.insert(rows, muted(noctalia.tr("stale_limit"), 10)) end
  local cd = shared.formatCountdownShort(w.resetIso)
  if cd then
    table.insert(rows, ui.label({ text = noctalia.tr("in_time", { time = cd }), fontSize = 11 }))
    local at = resetAt(w.resetIso)
    if at then table.insert(rows, muted(`({at})`, 10)) end
  end
  slot.rows = rows
  if buildSlots then table.insert(buildSlots, slot) end
  return ui.column({ key = `block-{side}-{w.id}`, gap = 3, align = "center", flexGrow = big and 3 or 2 }, rows)
end

local function statCell(label, tokens, cost, rate)
  return ui.column({ gap = 2, align = "center", flexGrow = 1 }, {
    muted(label, 12),
    ui.label({ text = formatTokens(tokens), fontSize = 17, fontWeight = "medium", color = ACCENT, maxLines = 1 }),
    muted(formatCost(cost, rate), 10),
  })
end

local function consumptionRow(todayTokens, pd, rate)
  return ui.row({ align = "start", justify = "space_between" }, {
    statCell(noctalia.tr("today"), todayTokens, pd.today_cost, rate),
    statCell(noctalia.tr("week"), pd.week_tokens, pd.week_cost, rate),
    statCell(noctalia.tr("month"), pd.month_tokens, pd.month_cost, rate),
  })
end

local function miniChart(side, daily, dailyCosts, rate, scaleMax)
  if type(daily) ~= "table" then daily = {} end
  if type(dailyCosts) ~= "table" then dailyCosts = {} end
  -- Both columns share one scale (scaleMax) so bar heights compare across accounts.
  local maxVal = math.max(1, tonumber(scaleMax) or 0)
  for _, v in daily do maxVal = math.max(maxVal, tonumber(v) or 0) end
  local labels = {}
  for d in (noctalia.tr("days")):gmatch("[^,]+") do table.insert(labels, d) end
  local todayIdx = shared.todayIndex()
  local barH = 34
  local hoverDay = (hovered and hovered.side == side) and hovered.day or nil

  local cols = {}
  for i = 1, 7 do
    local v = tonumber(daily[i]) or 0
    local h = (v > 0) and math.max(3, math.floor(v / maxVal * barH)) or 0
    local isToday, isHover = i == todayIdx, i == hoverDay
    local fill = isToday and ACCENT or "on_surface/0.14"
    if isHover then fill = isToday and `{ACCENT}/0.75` or "on_surface/0.35" end
    table.insert(cols, ui.column({
      key = `day-{side}-{i}`, flexGrow = 1, gap = 3, align = "center",
      onHover = function(state)
        if state == "true" then
          hovered = { side = side, day = i }
        elseif hoverDay == i then
          hovered = nil
        else
          return
        end
        render()
      end,
    }, {
      ui.column({ height = barH, justify = "end", align = "center" }, {
        ui.box({ width = isHover and 16 or 12, height = h, radius = 3, fill = fill }),
      }),
      ui.label({ text = labels[i] or tostring(i), fontSize = 9,
        color = (isToday or isHover) and ACCENT or "on_surface_variant" }),
    }))
  end

  local detail = noctalia.tr("last_7_days")
  if hoverDay then
    detail = `{labels[hoverDay] or hoverDay} · {formatTokens(daily[hoverDay])} · {formatCost(dailyCosts[hoverDay], rate)}`
  end
  return ui.column({ gap = 4, align = "stretch" }, {
    ui.row({ gap = 4, align = "end" }, cols),
    ui.label({ text = detail, fontSize = 10, color = hoverDay and ACCENT or "on_surface_variant", maxLines = 1 }),
  })
end

local function accountColumn(side, index, profileName, rate, scaleMax)
  local title = ui.row({ gap = 8, align = "center" }, {
    ui.label({ text = accountTitle(index), fontSize = 15, fontWeight = "bold" }),
  })

  local pd = shared.findProfile(usage, profileName) and shared.accountProjection(usage, profileName)
  if not pd then
    return card({
      title,
      ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = "user-off", size = 18, color = "on_surface_variant" }),
        ui.label({ text = noctalia.tr("profile_missing", { name = profileName }), fontSize = 12,
          color = "on_surface_variant", flexGrow = 1, maxLines = 2 }),
      }),
    }, { key = `col-{side}`, width = COLUMN_W })
  end

  local todayTokens = (type(pd.daily) == "table" and pd.daily[shared.todayIndex()]) or 0
  local charging = (tonumber(todayTokens) or 0) > 0

  local blocks, sessionPace = {}, nil
  for _, w in shared.windows(pd) do
    local big = w.kind == "session"
    if big then sessionPace = paceLabel(w.pace) end
    table.insert(blocks, gaugeBlock(side, w, big, charging))
  end

  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = accountTitle(index), fontSize = 15, fontWeight = "bold" }),
      muted(`{shared.planName(pd.subscription, pd.tier)} · {profileName}`, 11),
    }),
    ui.row({ gap = 6, align = "end", justify = "center" }, blocks),
  }
  if sessionPace then
    table.insert(children, ui.label({ text = sessionPace, fontSize = 11, color = "on_surface_variant" }))
  end
  table.insert(children, ui.separator({}))
  table.insert(children, consumptionRow(todayTokens, pd, rate))
  table.insert(children, miniChart(side, pd.daily, pd.daily_costs, rate, scaleMax))
  return card(children, { key = `col-{side}`, width = COLUMN_W })
end

-- ── other machines strip ────────────────────────────────────────────────────

local function machinesStrip(left, right)
  local items = {}
  if type(usage.profile_data) == "table" then
    -- Machines sharing a column's account are already in that column's totals; the
    -- strip only names which one, so nothing is counted twice.
    local owner = {}
    for n, prof in { [1] = left, [2] = right } do
      for _, m in shared.accountMachines(usage, prof) do owner[m.name] = n end
    end
    for _, p in usage.profile_data do
      if type(p) == "table" and p.name ~= left and p.name ~= right and p.name ~= "default" then
        local tag = owner[p.name] and ` → {accountTitle(owner[p.name])}` or ""
        table.insert(items, `{p.name} {formatTokens(p.week_tokens)}{tag}`)
      end
    end
  end
  if #items == 0 then return nil end
  return card({
    ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "devices", size = 14, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr("other_machines"), fontSize = 12, fontWeight = "medium" }),
      muted(noctalia.tr("other_machines_note"), 11),
    }),
    ui.label({ text = table.concat(items, "   ·   "), fontSize = 12 }),
  }, { gap = 4, padding = 10 })
end

-- Both accounts added together (the script's top-level aggregate), Year in front.
local function allBanner(rate)
  local pd = shared.projection(usage, "all")
  if not pd then return nil end
  local todayTokens = (type(pd.daily) == "table" and pd.daily[shared.todayIndex()]) or 0
  local yearCell = ui.column({ gap = 2, align = "center", flexGrow = 1.4 }, {
    ui.label({ text = `★ {noctalia.tr("year")}`, fontSize = 12, fontWeight = "bold", color = ACCENT }),
    ui.label({ text = formatTokens(pd.year_tokens), fontSize = 22, fontWeight = "bold", color = ACCENT, maxLines = 1 }),
    muted(formatCost(pd.year_cost, rate), 11),
  })
  return card({
    ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "sum", size = 14, color = ACCENT }),
      ui.label({ text = noctalia.tr("all_accounts"), fontSize = 12, fontWeight = "medium" }),
    }),
    ui.row({ align = "end", justify = "space_between" }, {
      statCell(noctalia.tr("today"), todayTokens, pd.today_cost, rate),
      statCell(noctalia.tr("week"), pd.week_tokens, pd.week_cost, rate),
      statCell(noctalia.tr("month"), pd.month_tokens, pd.month_cost, rate),
      yearCell,
    }),
  }, { gap = 6, padding = 12 })
end

-- ── render ──────────────────────────────────────────────────────────────────

local function notice(glyph, text)
  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, {
    header(),
    card({
      ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = glyph, size = 20, color = "on_surface_variant" }),
        ui.label({ text = text, color = "on_surface_variant", flexGrow = 1, maxLines = 3 }),
      }),
    }),
  }))
end

function render()
  if not isOpen then return end

  if type(status) == "table" and status.available == false then
    notice("robot-off", status.message ~= "" and status.message or noctalia.tr("unavailable"))
    return
  end
  if type(usage) ~= "table" then
    notice("robot", noctalia.tr("loading"))
    return
  end

  local left = noctalia.getConfig("left_profile") or "default"
  local right = noctalia.getConfig("right_profile") or "pro2"
  local key = `{tostring(usage)}|{tostring(status)}|{left}|{right}|{os.date("%H:%M")}|`
    .. (hovered and `{hovered.side}{hovered.day}` or "")
  if key == cached.key and cached.root then
    for _, slot in cached.slots do
      local img = gaugeImage(slot.key, slot.w, slot.h, slot.percent, slot.role, slot.charging)
      if img then slot.rows[1] = img end
    end
    panel.render(cached.root)
    return
  end
  buildSlots = {}
  local rate = usage.usd_eur_rate

  local scaleMax = 0
  for _, name in { left, right } do
    local pd = shared.findProfile(usage, name) and shared.accountProjection(usage, name)
    if pd and type(pd.daily) == "table" then
      for _, v in pd.daily do scaleMax = math.max(scaleMax, tonumber(v) or 0) end
    end
  end

  local body = {
    header(),
    ui.row({ gap = 12, align = "stretch", flexGrow = 1 }, {
      accountColumn("left", 1, left, rate, scaleMax),
      accountColumn("right", 2, right, rate, scaleMax),
    }),
  }
  local all = allBanner(rate)
  if all then table.insert(body, all) end
  local strip = machinesStrip(left, right)
  if strip then table.insert(body, strip) end
  local root = ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, body)
  cached.key, cached.root, cached.slots = key, root, buildSlots
  buildSlots = nil
  panel.render(root)
end

-- ── wiring ──────────────────────────────────────────────────────────────────

noctalia.state.watch("usage", function(value)
  usage = value
  render()
end)

noctalia.state.watch("status", function(value)
  status = value
  render()
end)

function onOpen(_context)
  isOpen = true
  hovered = nil
  clock, sinceDraw = 0, 0
  gauges = {} -- levels rise from empty on every open
  cached.key = nil
  usage = noctalia.state.get("usage")
  status = noctalia.state.get("status")
  panel.setNeedsFrameTick(true)
  render()
end

function onClose()
  isOpen = false
  panel.setNeedsFrameTick(false)
end

function onFrameTick(deltaMs)
  if not isOpen then
    panel.setNeedsFrameTick(false)
    return
  end
  local dt = tonumber(deltaMs) or 16
  clock += dt
  sinceDraw += dt
  for _, g in gauges do
    stepGauge(g, dt, true)
  end
  if sinceDraw >= FRAME_MS then
    sinceDraw = 0
    frameSeq += 1
    render()
  end
end

function update()
  render()
end
