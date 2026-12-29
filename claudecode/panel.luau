--!nonstrict
-- AI usage — click panel with six tabs: All, Claude, Codex, OpenCode, Antigravity, Local.
--
-- All: every account of every tool as a small card, the week stacked per tool and the
-- grand total. Codex / OpenCode / Antigravity: data of get-tools-usage (state "tools").
-- Claude: two accounts side by side. Left column: the left_profile setting (default "default", Pro 1); right column:
-- right_profile (default "pro2", Pro 2). Each column shows one liquid gauge per rate
-- window, the account's tokens / cost and a compact 7-day chart. Every machine's
-- sessions (synced ones included) are added to the column of the account they were
-- billed to; the strip at the bottom lists them per machine.
--
-- The liquid gauges port frostalia's NLiquidBattery (Widgets/NLiquidBattery.qml and
-- Helpers/BatteryLiquid.js, https://github.com/luniiya/frostalia, GPL-3.0): two
-- sine waves sliding opposite ways inside a capsule, bubbles rising with a wobble.
-- Noctalia has no vector primitive, so each frame is an SVG (rasterized by librsvg)
-- written to the runtime dir; two files per gauge alternate so the image reloads.
--
--   panel.render(tree) / panel.close()
--   panel.setNeedsFrameTick(b)   onFrameTick(deltaMs) every frame while true
--
-- The same script is the plugin's desktop widget (desktop and lock screen): there
-- the host is desktopWidget, the widget draws its own background at a fixed width,
-- it is "open" while visible (onSuspend / onResume) and has no settings, close
-- button, tooltips or hover (the lock screen cannot use them).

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
local overflow = require("./overflow.luau")
local formatTokens, formatCost = shared.formatTokens, shared.formatCost
local paceLabel, paceColor = shared.paceLabel, shared.paceColor
local round = shared.round

-- Both globals exist in every entry and neither call fails, so the host is told
-- apart by "accent": a [[desktop_widget]] setting (default "primary") that the
-- panel does not have.
local ACCENT = noctalia.getConfig("accent")
local isDesktop = ACCENT ~= nil
local host = isDesktop and desktopWidget or panel
local PANEL_W = 600 -- the [[panel]] width, drawn by the widget itself on the desktop
if type(ACCENT) ~= "string" or ACCENT == "" then ACCENT = "primary" end
local FRAME_MS = 16 -- ~60 fps redraw while open, like the native QML animation
local COLUMN_W = 276 -- two equal columns in the 600 px panel
local TAU = math.pi * 2

local usage = noctalia.state.get("usage")
local status = noctalia.state.get("status")
local tools = noctalia.state.get("tools")
local switch = noctalia.state.get("switch") -- account switch in progress or failed

-- Tabs of the panel. The last one used is kept in the plugin's data dir. The desktop
-- widget always shows All, every tool at once: the lock screen takes no clicks.
local TABS = {
  { id = "all", glyph = "layout-grid" },
  { id = "claude", glyph = "robot" },
  { id = "codex", glyph = "brand-openai" },
  { id = "opencode", glyph = "terminal-2" },
  { id = "antigravity", glyph = "planet" },
  { id = "local", glyph = "cpu" },
}
local TOOL_COLOR = { claude = ACCENT, codex = "tertiary", opencode = "secondary", antigravity = "#E69F00", ["local"] = "#56B4E9" }

local function tabFile() return `{noctalia.pluginDataDir()}/tab` end

local function validTab(id)
  for _, t in TABS do
    if t.id == id then return id end
  end
  return nil
end

local tab = isDesktop and "all" or validTab(noctalia.readFile(tabFile())) or "all"

local isOpen = false
local hovered = nil -- { side = "left"|"right", day = 1..7 } while over a daily bar
local clock = 0 -- ms since the panel opened
-- Every frame is written under a new file name. Since Noctalia 5.6.0-r6532
-- (texture sharing, 28/11/2026) a texture is shared by path, so the two
-- alternating names used before kept showing the first frames loaded: the
-- liquid stayed empty and the bubbles froze. Old frames are deleted.
local frameSeq = 0
local KEEP_FRAMES = 30 -- per gauge (>= 0.5 s): never delete a frame the async decoder may still read
local gauges = {} -- per-gauge animation state, keyed "<side>:<window id>"
-- Noctalia stops a script call after 25 ms of CPU and, after five such calls in a
-- minute, disables the panel until it is reloaded (script_runtime.cpp kCallBudget).
-- Building an SVG costs a few ms (more for an overflowing gauge) and the GC can add
-- as much again. So each gauge keeps its own frame clock (a new frame every
-- FRAME_MS) and one call writes at most MAX_WRITES frames, and none once
-- FRAME_BUDGET_MS is spent: the work spreads over the ticks (the compositor sends
-- one per refresh) and a gauge left out keeps its frame and goes first next time.
local FRAME_BUDGET_MS = 6
local MAX_WRITES = 2
local HEAVY_MS = 12 -- a call this long (GC, busy CPU) leaves one write per call…
local calm = 0 -- …for this many ms of animation clock
local callStart = nil -- os.clock() at the start of the current call
local written = 0 -- gauge frames written in the current render
local rotation = 0
local function overBudget()
  return written >= (calm > 0 and 1 or MAX_WRITES)
    or (written > 0 and callStart ~= nil and (os.clock() - callStart) * 1000 > FRAME_BUDGET_MS)
end
local outDir = nil
-- Frame files are shared by path, so each running copy (panel, desktop, lock
-- screen on every output) writes under its own prefix.
math.randomseed(os.time() + math.floor((os.clock() % 1) * 1e6))
local INSTANCE = isDesktop and string.format("d%x", math.random(1, 0x7fffffff)) or "p"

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

local function bubbleAbove(y, surfaceY, a)
  local band = math.max(1, a)
  return math.max(0, math.min(1, (surfaceY + band - y) / (2 * band)))
end

local function bubblePeakOpacity(above) return 0.4 + (0.85 - 0.4) * above end

local function hexRgb(hex)
  local r, g, b = tostring(hex):match("^#?(%x%x)(%x%x)(%x%x)")
  if not r then return 255, 255, 255 end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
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
      if b.t >= b.spec.duration then
        if g.ov and g.shown >= 0.999 then
          local s = b.spec
          overflow.bubbleTop(g.ov, s.x + s.wobble * math.sin(TAU * s.cycles), s.size)
        end
        b.spec = bubbleSpec(g.w, g.h)
        b.rising, b.t, b.wait = false, 0, b.spec.rest * (0.2 + b.index * 0.3)
      end
    else
      b.wait -= dt
      if b.wait <= 0 then b.rising, b.t = true, 0 end
    end
  end
  if g.ov then overflow.step(g.ov, dt / 1000, g.shown >= 0.999) end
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

  -- An overflowing gauge draws into margins around itself (see gaugeImage).
  local mx, top, bot = 0, 0, 0
  if g.ov then mx, top, bot = overflow.margins(w, h) end
  local vw, vh = w + 2 * mx, h + top + bot
  local parts = {
    `<svg xmlns="http://www.w3.org/2000/svg" width="{num(vw * px)}" height="{num(vh * px)}" viewBox="{num(-mx)} {num(-top)} {num(vw)} {num(vh)}">`,
    `<defs><clipPath id="c"><rect width="{w}" height="{h}" rx="{num(r)}" ry="{num(r)}"/></clipPath></defs>`,
    g.ov and overflow.under(g.ov, liquid) or "",
    `<rect width="{w}" height="{h}" rx="{num(r)}" ry="{num(r)}" fill="{background}"/>`,
    `<g clip-path="url(#c)">`,
    `<path transform="translate({num(backX)} {num(levelY)})" d="{g.backPath}" fill="{liquid}" fill-opacity="0.45"/>`,
    `<path transform="translate({num(frontX)} {num(levelY)})" d="{g.frontPath}" fill="{liquid}"/>`,
  }

  if bubbling then
    local lr, lg, lb = hexRgb(liquid)
    local surfaceY = levelY + a
    for _, b in g.bubbles do
      if b.rising then
        local p = b.t / b.spec.duration
        p = 1 - math.cos(p * math.pi / 2) -- Easing.InSine
        local s = b.spec
        local start, finish = h + s.size / 2, -s.size / 2
        local x = s.x + s.wobble * math.sin(p * TAU * s.cycles)
        local y = start + (finish - start) * p
        local above = bubbleAbove(y, surfaceY, a)
        local op = bubbleOpacity(p, bubblePeakOpacity(above))
        if op > 0.005 then
          local cr = math.floor(255 + (lr - 255) * above + 0.5)
          local cg = math.floor(255 + (lg - 255) * above + 0.5)
          local cb = math.floor(255 + (lb - 255) * above + 0.5)
          table.insert(parts, `<circle cx="{num(x)}" cy="{num(y)}" r="{num(s.size / 2)}" fill="rgb({cr},{cg},{cb})" fill-opacity="{num(op)}"/>`)
        end
      end
    end
  end

  table.insert(parts, `</g>`)
  if g.ov then table.insert(parts, overflow.over(g.ov, liquid)) end
  table.insert(parts, `</svg>`)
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
local gaugeView
local function gaugeImage(key, w, h, percent, role, charging, spill)
  local dir = frameDir()
  if not dir then return nil end
  local g = gaugeState(key, w, h, fillFraction(percent))
  g.charging = charging
  if spill and not g.ov then
    g.ov = overflow.new(w, h)
  elseif not spill then
    g.ov = nil
  end
  local liquid = ring.color(role, nil, false)
  local background = ring.color("surface_container_highest", "surface_container", true)
  local name = `tungsten-claudecode-{INSTANCE}-{safeKey(key)}`
  g.name = name
  local path = `{dir}/{name}-{frameSeq}.svg`
  -- Keep the current frame when the budget is spent (unless the frame's size
  -- changed), or when this frame number is already written: a file is never
  -- rewritten under the same name (textures are shared by path).
  local due = not g.drawnAt or clock - g.drawnAt >= FRAME_MS
  if g.path and g.pathOv == (g.ov ~= nil) and (path == g.path or not due or overBudget()) then
    return gaugeView(g, key, w, h)
  end
  -- Several new gauges at once (a tab opens): the ones past the budget show an empty
  -- capsule until the next tick instead of all being drawn in this call.
  if not g.path and overBudget() then
    local mx, bot = 0, 0
    if g.ov then mx, _, bot = overflow.margins(w, h) end
    return ui.column({ key = `gauge-{key}`, width = w + 2 * mx, height = h + bot, align = "center" }, {
      ui.box({ width = w, height = h, radius = w / 2, fill = "surface_container_highest" }),
    })
  end
  written += 1
  g.drawnAt = clock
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
  g.files = g.files or {}
  if path ~= g.path then
    g.prevPath, g.path, g.pathOv = g.path, path, g.ov ~= nil
    table.insert(g.files, path)
    if #g.files > KEEP_FRAMES then noctalia.removeFile(table.remove(g.files, 1)) end
  end
  return gaugeView(g, key, w, h)
end

-- Double buffer. Since Noctalia 5.6 (async texture cache, 20/11/2026) an image
-- whose path changes is blank until the new file is decoded, which made the
-- gauges blink. The lower image holds the previous frame: the upper image
-- still holds that file, so it comes straight from the cache, and it shows
-- through while the new frame decodes. The lower image is listed first so it
-- takes its lease before the upper one lets go of the file.
gaugeView = function(g, key, w, h)
  local path = g.path
  if g.ov then
    -- Overflowing, the frame is larger than the gauge (margins for the film,
    -- puddle and bubbles): the block widens by the side margins, the frame is
    -- shifted up over what sits above, and the bottom margin moves the labels
    -- down under the puddle.
    local mx, top, bot = overflow.margins(w, h)
    local iw, ih = w + 2 * mx, h + top + bot
    return ui.column({ key = `gauge-{key}`, width = iw, height = h + bot, gap = 0 }, {
      ui.image({ key = "under", path = g.prevPath or path, width = iw, height = ih, translateY = -top }),
      ui.image({ key = "over", path = path, width = iw, height = ih, translateY = -top - ih }),
    })
  end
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

local setTab -- defined with the wiring

local function tabBar()
  local buttons = {}
  for _, t in TABS do
    local text = noctalia.tr(`tabs.{t.id}`)
    table.insert(buttons, ui.button({
      key = `tab-{t.id}`, flexGrow = 5 + #text, controlSize = "sm", glyph = t.glyph, text = text, -- 5: glyph and padding
      fontSize = 11, -- six tabs on one line
      variant = t.id == tab and "primary" or "ghost",
      onClick = function() setTab(t.id) end,
    }))
  end
  return ui.row({ key = "tabs", gap = 4, padding = 4, fill = "surface_container/0.45", radius = 12 }, buttons)
end

local function header()
  local loading = type(status) == "table" and status.state == "loading"
  if isDesktop then
    return ui.row({ gap = 10, align = "center" }, {
      ui.glyph({ name = loading and "loader-2" or "robot", size = 22, color = ACCENT }),
      ui.label({ text = noctalia.tr("title_panel"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
    })
  end
  return ui.row({ gap = 10, align = "center" }, {
    ui.glyph({ name = "robot", size = 22, color = ACCENT }),
    ui.label({ text = noctalia.tr("title_panel"), fontSize = 16, fontWeight = "bold", flexGrow = 1 }),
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


-- weekOut = the plan-wide week window when it is used up (>= 100 %), else nil.
-- Then no message goes through whatever the 5-hour window says, so the session
-- gauge stands for the week: full, red, the week's percentage, the week's reset.
-- compact = the smaller gauges of the All tab.
local function gaugeBlock(side, w, big, charging, weekOut, compact)
  local blocked = weekOut ~= nil and w.kind == "session"
  local role = blocked and shared.LIMIT_RED or paceColor(w.status, ACCENT)
  local percent = blocked and math.max(100, weekOut.percent) or w.percent
  local gw, gh = big and 88 or 52, big and 136 or 100
  if compact then gw, gh = big and 52 or 38, big and 80 or 64 end
-- A gauge at 100 % overflows (a used-up week makes the session one full too).
  local spill = (tonumber(percent) or 0) >= 100 and (blocked or not w.stale)
  local slot = { key = `{side}:{w.id}`, w = gw, h = gh, percent = percent, role = role, charging = charging, spill = spill }
  local img = gaugeImage(slot.key, gw, gh, percent, role, charging, spill)
      or ui.progress({ progress = fillFraction(percent), fill = role, width = gw, height = 8 })

  local rows = {
    img,
    ui.label({ text = (w.stale and not blocked) and "—" or `{round(percent)}%`, fontSize = (big and not compact) and 20 or 15, fontWeight = "bold", color = role }),
    muted(shortLabel(w), 11),
  }
  if blocked then
    table.insert(rows, ui.label({ text = noctalia.tr("week_limit_reached"), fontSize = 10, color = role }))
  elseif w.stale then
    table.insert(rows, muted(noctalia.tr("stale_limit"), 10))
  end
  local resetIso = blocked and weekOut.resetIso or w.resetIso
  local cd = shared.formatCountdownShort(resetIso)
  if cd then
    table.insert(rows, ui.label({ text = noctalia.tr("in_time", { time = cd }), fontSize = 11 }))
    local at = not compact and resetAt(resetIso)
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

-- Seven day columns. bars(i, isToday, isHover) returns the boxes of one day, detail(i,
-- dayName) the line shown under the chart while that day is hovered.
local function dayChart(side, barH, bars, detail)
  local labels = {}
  for d in (noctalia.tr("days")):gmatch("[^,]+") do table.insert(labels, d) end
  local todayIdx = shared.todayIndex()
  local hoverDay = (hovered and hovered.side == side) and hovered.day or nil

  local cols = {}
  for i = 1, 7 do
    local isToday, isHover = i == todayIdx, i == hoverDay
    table.insert(cols, ui.column({
      key = `day-{side}-{i}`, flexGrow = 1, gap = 3, align = "center",
      onHover = not isDesktop and function(state)
        if state == "true" then
          hovered = { side = side, day = i }
        elseif hoverDay == i then
          hovered = nil
        else
          return
        end
        render()
      end or nil,
    }, {
      ui.column({ height = barH, justify = "end", align = "center", gap = 1 }, bars(i, isToday, isHover)),
      ui.label({ text = labels[i] or tostring(i), fontSize = 9,
        color = (isToday or isHover) and ACCENT or "on_surface_variant" }),
    }))
  end
  return ui.column({ gap = 4, align = "stretch" }, {
    ui.row({ gap = 4, align = "end" }, cols),
    ui.label({ text = hoverDay and detail(hoverDay, labels[hoverDay] or hoverDay) or noctalia.tr("last_7_days"),
      fontSize = 10, color = hoverDay and ACCENT or "on_surface_variant", maxLines = 1 }),
  })
end

local function miniChart(side, daily, dailyCosts, rate, scaleMax)
  if type(daily) ~= "table" then daily = {} end
  if type(dailyCosts) ~= "table" then dailyCosts = {} end
-- Both columns share one scale (scaleMax) so bar heights compare across accounts.
  local maxVal = math.max(1, tonumber(scaleMax) or 0)
  for _, v in daily do maxVal = math.max(maxVal, tonumber(v) or 0) end
  local barH = 34
  return dayChart(side, barH, function(i, isToday, isHover)
    local v = tonumber(daily[i]) or 0
    local fill = isToday and ACCENT or "on_surface/0.14"
    if isHover then fill = isToday and `{ACCENT}/0.75` or "on_surface/0.35" end
    return { ui.box({ width = isHover and 16 or 12, radius = 3, fill = fill,
      height = (v > 0) and math.max(3, math.floor(v / maxVal * barH)) or 0 }) }
  end, function(i, day)
    return `{day} · {formatTokens(daily[i])} · {formatCost(dailyCosts[i], rate)}`
  end)
end

-- The card of one account, whatever the tool. opts: { side, title, subtitle, note (warning
-- line), compact, scaleMax }. pd is a projection (shared.projection) or an account of
-- get-tools-usage; without `limits` rows a tool account has no gauges.
local function usageCard(pd, rate, opts)
  local side, compact = opts.side, opts.compact
  local todayTokens = (type(pd.daily) == "table" and pd.daily[shared.todayIndex()]) or 0
  local charging = (tonumber(todayTokens) or 0) > 0

  local windows = opts.noLimits and {} or shared.windows(pd)
  local weekOut = nil
  for _, w in windows do
    if w.kind ~= "session" and (w.model == nil or w.model == "") and not w.stale and w.percent >= 100 then
      weekOut = w
    end
  end
  local blocks, sessionPace = {}, nil
  for _, w in windows do
    local big = w.kind == "session"
    if big and not weekOut then sessionPace = paceLabel(w.pace) end
    table.insert(blocks, gaugeBlock(side, w, big, charging, weekOut, compact))
  end

  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.label({ text = opts.title, fontSize = 15, fontWeight = "bold" }),
      ui.label({ text = opts.subtitle or "", fontSize = 11, color = "on_surface_variant", maxLines = 1, flexGrow = 1 }),
    }),
  }
  if #blocks > 0 and compact then
    -- One row: the gauges, then today and the month (the week is in the chart below).
    table.insert(blocks, ui.column({ gap = 10, flexGrow = 2, align = "center", justify = "center" }, {
      statCell(noctalia.tr("today"), todayTokens, pd.today_cost, rate),
      statCell(noctalia.tr("month"), pd.month_tokens, pd.month_cost, rate),
    }))
    table.insert(children, ui.row({ gap = 4, align = "end", justify = "center" }, blocks))
    if opts.note then
      table.insert(children, ui.label({ text = opts.note, fontSize = 11, color = "error", maxLines = 4 }))
    end
    return card(children, { key = `col-{side}`, width = COLUMN_W })
  end
  if #blocks > 0 then
    table.insert(children, ui.row({ gap = 6, align = "end", justify = "center" }, blocks))
  elseif not opts.hideNoLimits then
    table.insert(children, muted(noctalia.tr("no_limits"), 11))
  end
  if opts.note then
    table.insert(children, ui.label({ text = opts.note, fontSize = 11, color = "error", maxLines = 4 }))
  elseif sessionPace and not compact then
    table.insert(children, ui.label({ text = sessionPace, fontSize = 11, color = "on_surface_variant" }))
  end
  if opts.status then table.insert(children, opts.status) end
  if #blocks > 0 and not compact then table.insert(children, ui.separator({})) end
  table.insert(children, consumptionRow(todayTokens, pd, rate))
  if opts.extra then table.insert(children, opts.extra) end
  if not compact then
    table.insert(children, miniChart(side, pd.daily, pd.daily_costs, rate, opts.scaleMax))
  end
  return card(children, { key = `col-{side}`, width = opts.width or COLUMN_W })
end

local function accountColumn(side, index, profileName, rate, scaleMax, compact)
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

  return usageCard(pd, rate, {
    side = side, title = accountTitle(index), scaleMax = scaleMax, compact = compact,
    subtitle = `{shared.planName(pd.subscription, pd.tier)} · {profileName}`,
    note = pd.login_expired and shared.loginExpiredText(profileName) or nil,
  })
end

-- ── other machines strip ────────────────────────────────────────────────────

local function machinesStrip(left, right)
  local items = {}
  if type(usage.profile_data) == "table" then
    -- A machine's sessions are already in the totals of the column whose account
    -- they were billed to; the strip only names which ones, so nothing counts twice.
    local colAcct = {}
    for n, prof in { [1] = left, [2] = right } do
      local cp = shared.findProfile(usage, prof)
      colAcct[n] = cp and cp.account
    end
    for _, p in usage.profile_data do
      if type(p) == "table" and p.name ~= left and p.name ~= right and p.name ~= "default" then
        local billed, cols = shared.billedAccounts(p), {}
        for n = 1, 2 do
          if type(colAcct[n]) == "string" and colAcct[n] ~= "" and billed[colAcct[n]] then table.insert(cols, accountTitle(n)) end
        end
        local tag = #cols > 0 and ` → {table.concat(cols, " + ")}` or ""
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

-- Everything of `pd` added together, Year in front.
local function totalBanner(pd, title, rate)
  local todayTokens = (type(pd.daily) == "table" and pd.daily[shared.todayIndex()]) or 0
  local yearCell = ui.column({ gap = 2, align = "center", flexGrow = 1.4 }, {
    ui.label({ text = `★ {noctalia.tr("year")}`, fontSize = 12, fontWeight = "bold", color = ACCENT }),
    ui.label({ text = formatTokens(pd.year_tokens), fontSize = 22, fontWeight = "bold", color = ACCENT, maxLines = 1 }),
    muted(formatCost(pd.year_cost, rate), 11),
  })
  return card({
    ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = "sum", size = 14, color = ACCENT }),
      ui.label({ text = title, fontSize = 12, fontWeight = "medium" }),
    }),
    ui.row({ align = "end", justify = "space_between" }, {
      statCell(noctalia.tr("today"), todayTokens, pd.today_cost, rate),
      statCell(noctalia.tr("week"), pd.week_tokens, pd.week_cost, rate),
      statCell(noctalia.tr("month"), pd.month_tokens, pd.month_cost, rate),
      yearCell,
    }),
  }, { gap = 6, padding = 12 })
end

-- ── Codex and OpenCode ──────────────────────────────────────────────────────

local function toolData(id)
  local t = type(tools) == "table" and tools[id]
  return type(t) == "table" and t.found and t or nil
end

local function machineName(m) return m == "local" and noctalia.tr("this_machine") or m end

local function codexCard(a, n, count, rate, compact, scaleMax)
  local on = {}
  for _, m in a.login_on do table.insert(on, machineName(m)) end
  local plan = a.plan ~= "" and `ChatGPT {shared.shortModelName(a.plan)}` or nil
  return usageCard(a, rate, {
    side = `codex{n}`, compact = compact, scaleMax = scaleMax,
    title = count > 1 and `Codex {n}` or "Codex",
    subtitle = table.concat({ plan or noctalia.tr("codex_no_login"), #on > 0 and table.concat(on, ", ") or nil }, " · "),
    noLimits = #a.limits == 0,
    note = a.status == "expired" and noctalia.tr("codex_expired", { machine = on[1] or "" }) or nil,
  })
end

-- One colour per model, by rank over the year, so a model keeps it in every tab.
local MODEL_COLORS = { ACCENT, "tertiary", "secondary", "#E69F00", "#56B4E9", "#CC79A7", "#009E73", "#D55E00", "#F0E442" }
local OTHER_COLOR = "outline"

local function modelColors(total)
  local colors = {}
  for n, m in shared.modelList(total.year_models) do colors[m.name] = MODEL_COLORS[n] or OTHER_COLOR end
  return colors
end

local function percentText(share)
  if share > 0 and share < 0.001 then return "<0.1%" end
  if share < 1 and share >= 0.9995 then return ">99.9%" end
  return string.format((share < 0.1 or (share > 0.99 and share < 1)) and "%.1f%%" or "%.0f%%", share * 100)
end

-- One bar cut into the models used this month (else this year), each as wide as its
-- share; a tiny share keeps a visible sliver. Past MODEL_COLORS, one "other" segment.
local function modelBar(total, width, legendRows)
  local list, period = shared.modelList(total.month_models), "month"
  if #list == 0 then list, period = shared.modelList(total.year_models), "year" end
  local colors, parts, sum, other = modelColors(total), {}, 0, 0
  for _, m in list do
    if m.tokens > 0 then
      sum += m.tokens
      if colors[m.name] and colors[m.name] ~= OTHER_COLOR then
        table.insert(parts, { name = m.name:match("([^/]+)$") or m.name, tokens = m.tokens, color = colors[m.name] })
      else
        other += m.tokens
      end
    end
  end
  if other > 0 then table.insert(parts, { name = noctalia.tr("other_models"), tokens = other, color = OTHER_COLOR }) end
  if #parts == 0 then return nil end

  local gap, sliver = 2, 5
  local free = width - gap * (#parts - 1)
  local used, widest = 0, parts[1]
  for _, p in parts do
    p.width = math.max(sliver, math.floor(p.tokens / sum * free))
    used += p.width
    if p.width > widest.width then widest = p end
  end
  widest.width += free - used

  local boxes, names = {}, {}
  for n, p in parts do
    table.insert(boxes, ui.box({ key = `share-{n}`, width = p.width, height = 14, radius = math.min(4, p.width / 2), fill = p.color }))
    if n <= legendRows then
      table.insert(names, ui.row({ key = `share-name-{n}`, gap = 6, align = "center" }, {
        ui.box({ width = 8, height = 8, radius = 4, fill = p.color }),
        ui.label({ text = p.name, fontSize = 11, maxLines = 1, flexGrow = 1 }),
        muted(`{formatTokens(p.tokens)} · {percentText(p.tokens / sum)}`, 11),
      }))
    end
  end
  return ui.column({ key = "model-bar", gap = 6, align = "stretch" }, {
    ui.label({ text = noctalia.tr(period == "month" and "models_this_month" or "models_this_year"), fontSize = 12, fontWeight = "medium" }),
    ui.row({ gap = gap, align = "center" }, boxes),
    unpack(names),
  })
end

local MODEL_ROWS = 8 -- models shown at once; past that the list scrolls

-- Every model used, most used first, as horizontal bars; then this week's machines.
-- A column card lists this month; wide (rate given) lists the whole year with the cost.
local function modelsCard(total, width, rate)
  local wide = rate ~= nil
  local list = shared.modelList(wide and total.year_models or total.month_models)
  local rows = { ui.label({ text = noctalia.tr(wide and "models_this_year" or "models_this_month"), fontSize = 12, fontWeight = "medium" }) }
  local bars, colors = {}, modelColors(total)
  for _, m in list do
    local value = formatTokens(m.tokens)
    if wide then
      local month = tonumber(total.month_models[m.name]) or 0
      value = `{noctalia.tr("month")} {formatTokens(month)} · {noctalia.tr("year")} {value} · {formatCost(total.year_model_costs[m.name], rate)}`
    end
    table.insert(bars, ui.column({ key = `model-{m.name}`, gap = 3, align = "stretch" }, {
      ui.row({ gap = 8, align = "center" }, {
        ui.label({ text = m.name, fontSize = 11, maxLines = 1, flexGrow = 1 }),
        muted(value, 11),
      }),
      ui.progress({ progress = m.tokens / math.max(1, list[1].tokens), fill = wide and colors[m.name] or ACCENT, height = wide and 6 or 4 }),
    }))
  end
  if #list > MODEL_ROWS then
    -- In a content-sized panel a scroll takes its content's height: the column bounds it.
    table.insert(rows, ui.column({ key = "models-box", height = MODEL_ROWS * 34, clip = true, align = "stretch" }, {
      ui.scroll({ key = "models-scroll", flexGrow = 1, gap = 10 }, bars),
    }))
  else
    for _, b in bars do table.insert(rows, b) end
  end
  if #list == 0 then table.insert(rows, muted(noctalia.tr(wide and "nothing_this_year" or "nothing_this_month"), 11)) end
  local machines = {}
  for _, m in shared.modelList(total.machines) do
    table.insert(machines, `{machineName(m.name)} {formatTokens(m.tokens)}`)
  end
  if #machines > 0 then
    table.insert(rows, ui.separator({}))
    table.insert(rows, ui.label({ text = `{noctalia.tr("week")} · {table.concat(machines, " · ")}`,
      fontSize = 11, color = "on_surface_variant", maxLines = 2 }))
  end
  if (tonumber(total.unpriced_tokens) or 0) > 0 then
    table.insert(rows, ui.label({ text = noctalia.tr("unpriced", { tokens = formatTokens(total.unpriced_tokens) }),
      fontSize = 10, color = "on_surface_variant", maxLines = 2 }))
  end
  return card(rows, { key = "models", width = width })
end

-- Cards two by two; an odd last one keeps its width.
local function cardRows(cards)
  local rows = {}
  for i = 1, #cards, 2 do
    table.insert(rows, ui.row({ key = `cards-{i}`, gap = 12, align = "stretch" }, { cards[i], cards[i + 1] }))
  end
  -- More accounts than the panel can hold: they scroll, the rest stays in view.
  if #rows > 2 then return { ui.scroll({ flexGrow = 1, gap = 12 }, rows) } end
  return rows
end

local function toolMissing(id)
  local key = tools == nil and "loading_tools" or (tools.error == "python3" and "python_missing") or `{id}_missing`
  return card({
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = tools == nil and "loader-2" or "terminal-2", size = 20, color = "on_surface_variant" }),
      ui.label({ text = noctalia.tr(key), fontSize = 12, color = "on_surface_variant", flexGrow = 1, maxLines = 4 }),
    }),
  }, { key = `missing-{id}` })
end

local function codexTab(rate)
  local t = toolData("codex")
  if not t then return { toolMissing("codex") } end
  local cards, scaleMax = {}, 0
  for _, a in t.accounts do
    for _, v in a.daily do scaleMax = math.max(scaleMax, tonumber(v) or 0) end
  end
  for n, a in t.accounts do table.insert(cards, codexCard(a, n, #t.accounts, rate, false, scaleMax)) end
  table.insert(cards, modelsCard(t.total, COLUMN_W))
  local body = cardRows(cards)
  table.insert(body, totalBanner(t.total, noctalia.tr("all_codex"), rate))
  return body
end

-- OpenCode's free limit: red with the reset time while it holds, else the last one, muted.
local function freeLimitLine(total)
  local l, on = shared.freeLimit(total)
  if not l then return muted(noctalia.tr("free_limit_none"), 11) end
  local machine = machineName(l.machine)
  if not on then
    return muted(noctalia.tr("free_limit_last", { machine = machine,
      hit = os.date("%d/%m %H:%M", shared.resetEpoch(l.hit_at)), reset = os.date("%H:%M", shared.resetEpoch(l.resets_at)) }), 11)
  end
  return ui.row({ key = "free-limit", gap = 6, align = "center" }, {
    ui.glyph({ name = "alert-circle", size = 15, color = shared.LIMIT_RED }),
    ui.label({ text = noctalia.tr("free_limit_on", { machine = machine, at = resetAt(l.resets_at),
      time = shared.formatCountdownShort(l.resets_at) }),
      fontSize = 12, fontWeight = "bold", color = shared.LIMIT_RED, maxLines = 2, flexGrow = 1 }),
  })
end

local function opencodeTab(rate)
  local t = toolData("opencode")
  if not t then return { toolMissing("opencode") } end
  local bar = modelBar(t.total, 2 * COLUMN_W + 12 - 28, 4)
  local body = {
    usageCard(t.total, rate, { side = "opencode", title = "OpenCode", subtitle = noctalia.tr("opencode_note"),
      noLimits = true, hideNoLimits = true, status = freeLimitLine(t.total), width = 2 * COLUMN_W + 12 }),
    modelsCard(t.total, 2 * COLUMN_W + 12, rate),
    totalBanner(t.total, noctalia.tr("all_opencode"), rate),
  }
  if bar then table.insert(body, 2, card({ bar }, { key = "model-share", width = 2 * COLUMN_W + 12 })) end
  return body
end

local function antigravityTab(rate)
  local t = toolData("antigravity")
  if not t then return { toolMissing("antigravity") } end
  return {
    ui.row({ gap = 12, align = "stretch" }, {
      usageCard(t.total, rate, { side = "antigravity", title = "Antigravity", subtitle = noctalia.tr("antigravity_note"),
        noLimits = #t.total.limits == 0 }),
      modelsCard(t.total, COLUMN_W),
    }),
    totalBanner(t.total, noctalia.tr("all_antigravity"), rate),
  }
end

-- Antigravity in the All tab: one line, a fifth card would not fit in the panel's height.
local function antigravityStrip(total, rate)
  local w = shared.windows({ limits = total.limits })[1]
  local children = {
    ui.box({ width = 8, height = 8, radius = 4, fill = TOOL_COLOR.antigravity }),
    ui.label({ text = "Antigravity", fontSize = 13, fontWeight = "bold" }),
  }
  if w and #total.limits > 0 then
    local cd = shared.formatCountdownShort(w.resetIso)
    local role = w.percent >= 100 and shared.LIMIT_RED or paceColor(w.status, ACCENT)
    table.insert(children, ui.progress({ progress = fillFraction(w.percent), fill = role, height = 6, flexGrow = 1 }))
    table.insert(children, ui.label({ text = w.stale and "—" or `{round(w.percent)}%`, fontSize = 13, fontWeight = "bold", color = role }))
    if cd then table.insert(children, muted(noctalia.tr("in_time", { time = cd }), 11)) end
  else
    table.insert(children, ui.label({ text = noctalia.tr("no_limits"), fontSize = 11, color = "on_surface_variant", flexGrow = 1 }))
  end
  table.insert(children, muted(`{noctalia.tr("today")} {formatTokens(total.daily[shared.todayIndex()])} · {noctalia.tr("month")} {formatTokens(total.month_tokens)}`, 11))
  return card({ ui.row({ gap = 8, align = "center" }, children) }, { key = "antigravity-strip", padding = 10 })
end

-- Models that run on the machine itself: no limit and no bill, only tokens.
local function localTab(rate)
  local t = toolData("local")
  if not t then return { toolMissing("local") } end
  local width = 2 * COLUMN_W + 12
  return {
    usageCard(t.total, rate, { side = "local", title = noctalia.tr("local_title"), subtitle = noctalia.tr("local_note"),
      noLimits = true, hideNoLimits = true, width = width }),
    modelsCard(t.total, width, rate),
    totalBanner(t.total, noctalia.tr("all_local"), rate),
  }
end

-- ── All tab ─────────────────────────────────────────────────────────────────

local SUMS = { "today_tokens", "week_tokens", "month_tokens", "year_tokens", "today_cost", "week_cost", "month_cost", "year_cost" }

local function allTab(left, right, rate)
  local cards = {}
  for index, name in { left, right } do
    if shared.findProfile(usage, name) then
      table.insert(cards, accountColumn(index == 1 and "left" or "right", index, name, rate, 0, true))
    end
  end
  local codex, opencode, onDevice = toolData("codex"), toolData("opencode"), toolData("local")
  local antigravity = toolData("antigravity")
  -- Its line takes the height of the last model names; the lock screen tile has a fixed box.
  local modelRows = antigravity and (isDesktop and 1 or 2) or 3
  for n, a in codex and codex.accounts or {} do
    table.insert(cards, codexCard(a, n, #codex.accounts, rate, true))
  end
  if opencode then
    table.insert(cards, usageCard(opencode.total, rate, { side = "opencode", title = "OpenCode", compact = true, noLimits = true,
      hideNoLimits = true, status = freeLimitLine(opencode.total),
      extra = modelBar(opencode.total, COLUMN_W - 28, modelRows) }))
  end

  -- One series per tool, stacked per day; their sum is the banner.
  local series, sum = {}, { daily = {}, daily_costs = {} }
  for _, f in SUMS do sum[f] = 0 end
  for i = 1, 7 do sum.daily[i], sum.daily_costs[i] = 0, 0 end
  for _, s in {
    { id = "claude", pd = shared.projection(usage, "all") },
    { id = "codex", pd = codex and codex.total },
    { id = "opencode", pd = opencode and opencode.total },
    { id = "antigravity", pd = antigravity and antigravity.total },
    { id = "local", pd = onDevice and onDevice.total },
  } do
    if s.pd then
      table.insert(series, s)
      for _, f in SUMS do sum[f] += tonumber(s.pd[f]) or 0 end
      for i = 1, 7 do
        sum.daily[i] += tonumber(s.pd.daily and s.pd.daily[i]) or 0
        sum.daily_costs[i] += tonumber(s.pd.daily_costs and s.pd.daily_costs[i]) or 0
      end
    end
  end

  local barH, top = 48, math.max(1, unpack(sum.daily))
  local chart = dayChart("all", barH, function(i, isToday, isHover)
    local boxes = {}
    for n = #series, 1, -1 do
      local v = tonumber(series[n].pd.daily and series[n].pd.daily[i]) or 0
      if v > 0 then
        table.insert(boxes, ui.box({ width = isHover and 20 or 16, radius = 2, height = math.max(2, math.floor(v / top * barH)),
          fill = `{TOOL_COLOR[series[n].id]}/{(isToday or isHover) and "1" or "0.5"}` }))
      end
    end
    return boxes
  end, function(i, day)
    local parts = {}
    for _, s in series do
      local v = tonumber(s.pd.daily and s.pd.daily[i]) or 0
      if v > 0 then table.insert(parts, `{noctalia.tr(`tabs.{s.id}`)} {formatTokens(v)}`) end
    end
    table.insert(parts, formatCost(sum.daily_costs[i], rate))
    return `{day} · {table.concat(parts, " · ")}`
  end)

  local legend = {}
  for _, s in series do
    -- Four entries with their cost fill the line: a fifth leaves room for the tokens only
    -- (the cost of a day is in its tooltip). A free tool never shows a cost.
    local cost = #series <= 4 and (tonumber(s.pd.month_cost) or 0) > 0 and ` · {formatCost(s.pd.month_cost, rate)}` or ""
    table.insert(legend, ui.row({ gap = #series > 4 and 4 or 6, align = "center" }, {
      ui.box({ width = 8, height = 8, radius = 4, fill = TOOL_COLOR[s.id] }),
      ui.label({ text = noctalia.tr(`tabs.{s.id}`), fontSize = 11, fontWeight = "medium" }),
      muted(`{formatTokens(s.pd.month_tokens)}{cost}`, 11),
    }))
  end

  local body = cardRows(cards)
  if antigravity then table.insert(body, antigravityStrip(antigravity.total, rate)) end
  table.insert(body, card({
    ui.row({ gap = 8, align = "center", justify = "space_between" }, { muted(noctalia.tr("month"), 11), unpack(legend) }),
    chart,
  }, { key = "by-tool", gap = 8, padding = 12 }))
  table.insert(body, totalBanner(sum, noctalia.tr("all_tools"), rate))
  return body
end

-- Which account Claude Code uses on this machine, and the button that changes it.
local function switchCard(left, right)
  local on, target = shared.accountSwitch(usage, left, right)
  if not target or isDesktop then return nil end
  local busy = type(switch) == "table" and switch.busy == true
  local failed = type(switch) == "table" and not busy and switch.error
  local rows = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = "user", size = 16, color = ACCENT }),
      ui.label({ text = on and noctalia.tr("switch.current", { name = accountTitle(on) }) or noctalia.tr("switch.unknown"),
        fontSize = 12, fontWeight = "medium", flexGrow = 1, maxLines = 1 }),
      ui.button({ key = "switch", glyph = busy and "loader-2" or "arrows-exchange", variant = "primary", controlSize = "sm",
        text = noctalia.tr(busy and "switch.busy" or "switch.button", { name = accountTitle(target) }), enabled = not busy,
        onClick = function() shared.requestSwitch(target == 1 and left or right) end }),
    }),
  }
  if failed then
    local key = failed == "login_needed" and "switch.login_needed" or failed == "busy" and "switch.locked" or "switch.failed"
    table.insert(rows, ui.label({ text = noctalia.tr(key, { profile = switch.profile or "" }), fontSize = 11, color = "error", maxLines = 3 }))
  end
  return card(rows, { key = "switch-card", gap = 6, padding = 10 })
end

local function claudeTab(left, right, rate)
  local scaleMax = 0
  for _, name in { left, right } do
    local pd = shared.findProfile(usage, name) and shared.accountProjection(usage, name)
    if pd and type(pd.daily) == "table" then
      for _, v in pd.daily do scaleMax = math.max(scaleMax, tonumber(v) or 0) end
    end
  end
  local body = {
    ui.row({ gap = 12, align = "stretch", flexGrow = 1 }, {
      accountColumn("left", 1, left, rate, scaleMax),
      accountColumn("right", 2, right, rate, scaleMax),
    }),
  }
  local switcher = switchCard(left, right)
  if switcher then table.insert(body, 1, switcher) end
  local all = shared.projection(usage, "all")
  if all then table.insert(body, totalBanner(all, noctalia.tr("all_accounts"), rate)) end
  local strip = machinesStrip(left, right)
  if strip then table.insert(body, strip) end
  return body
end

-- ── render ──────────────────────────────────────────────────────────────────

-- The panel host gives the tree its size and surface; the desktop widget draws both.
local function rootColumn(children)
  if isDesktop then
    return ui.column({ width = PANEL_W, padding = 18, gap = 12, align = "stretch",
      fill = "surface/0.92", radius = 16 }, children)
  end
  return ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children)
end

local function notice(glyph, text)
  local body = { header() }
  if not isDesktop then table.insert(body, tabBar()) end
  table.insert(body,
    card({
      ui.row({ gap = 8, align = "center" }, {
        ui.glyph({ name = glyph, size = 20, color = "on_surface_variant" }),
        ui.label({ text = text, color = "on_surface_variant", flexGrow = 1, maxLines = 3 }),
      }),
    }))
  host.render(rootColumn(body))
end

local renderNow
function render()
  local outer = callStart
  callStart = outer or os.clock()
  written = 0
  renderNow()
  callStart = outer
end

renderNow = function()
  if not isOpen then return end

  -- The Codex and OpenCode tabs do not need Claude's data (only its exchange rate).
  local claudeNeeded = tab == "all" or tab == "claude"
  if claudeNeeded and type(status) == "table" and status.available == false then
    notice("robot-off", status.message ~= "" and status.message or noctalia.tr("unavailable"))
    return
  end
  if claudeNeeded and type(usage) ~= "table" then
    notice("robot", noctalia.tr("loading"))
    return
  end

  local left = noctalia.getConfig("left_profile") or "default"
  local right = noctalia.getConfig("right_profile") or "pro2"
  local key = `{tab}|{tostring(tools)}|{tostring(usage)}|{tostring(status)}|{tostring(switch)}|{left}|{right}|{os.date("%H:%M")}|`
    .. (hovered and `{hovered.side}{hovered.day}` or "")
  if key == cached.key and cached.root then
    local n = #cached.slots
    rotation = n > 0 and (rotation % n) + 1 or 0
    for i = 0, n - 1 do
      local slot = cached.slots[(rotation + i - 1) % n + 1]
      local img = gaugeImage(slot.key, slot.w, slot.h, slot.percent, slot.role, slot.charging, slot.spill)
      if img then slot.rows[1] = img end
    end
    host.render(cached.root)
    return
  end
  buildSlots = {}
  local rate = type(usage) == "table" and usage.usd_eur_rate or 0

  local body
  if tab == "codex" then
    body = codexTab(rate)
  elseif tab == "opencode" then
    body = opencodeTab(rate)
  elseif tab == "antigravity" then
    body = antigravityTab(rate)
  elseif tab == "local" then
    body = localTab(rate)
  elseif tab == "claude" then
    body = claudeTab(left, right, rate)
  else
    body = allTab(left, right, rate)
  end
  if not isDesktop then table.insert(body, 1, tabBar()) end
  table.insert(body, 1, header())
  local root = rootColumn(body)
  cached.key, cached.root, cached.slots = key, root, buildSlots
  buildSlots = nil
  host.render(root)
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

noctalia.state.watch("switch", function(value)
  switch = value
  render()
end)

noctalia.state.watch("tools", function(value)
  tools = value
  render()
end)

-- Frames of the previous opening (or tab): the host shows the last tree for a moment
-- and still loads its images, so they are deleted half a second later.
local stale = {}
local staleAt = 0 -- animation clock from which they can go

local function removeStale()
  for _, f in stale do pcall(noctalia.removeFile, f) end
  stale = {}
end

-- Hand the frames this copy has on disk over to `stale`.
local function retireFrames()
  for _, g in gauges do
    for _, f in g.files or {} do table.insert(stale, f) end
    g.files = {}
  end
end

-- Forget the gauges on screen: the next render starts new ones, rising from empty.
local function resetGauges()
  retireFrames()
  frameSeq += 1 -- the frames just retired are never written again under the same name
  gauges = {}
  hovered = nil
  cached.key = nil
  staleAt = clock + 500
end

setTab = function(id)
  if id == tab or not validTab(id) then return end
  tab = id
  noctalia.writeFile(tabFile(), id)
  resetGauges()
  render()
end

-- `noctalia msg panel-open tungsten/claudecode:popout codex` opens on that tab.
function onOpen(context)
  isOpen = true
  if not isDesktop then tab = validTab(context) or tab end
  clock = 0
  resetGauges()
  tools = noctalia.state.get("tools")
  usage = noctalia.state.get("usage")
  status = noctalia.state.get("status")
  host.setNeedsFrameTick(true)
  render()
end

function onClose()
  isOpen = false
  host.setNeedsFrameTick(false)
end

-- Desktop widget: hidden (another workspace, screen locked or unlocked…) / shown.
function onSuspend() onClose() end
function onResume() onOpen() end
function onExit()
  onClose()
  retireFrames()
  removeStale()
end

function onFrameTick(deltaMs)
  if not isOpen then
    host.setNeedsFrameTick(false)
    return
  end
  callStart = os.clock()
  local dt = tonumber(deltaMs) or 16
  clock += dt
  local due = next(gauges) == nil
  for _, g in gauges do
    stepGauge(g, dt, true)
    if not g.drawnAt or clock - g.drawnAt >= FRAME_MS then due = true end
  end
  if due then
    frameSeq += 1
    render()
  end
  if clock > staleAt and #stale > 0 then removeStale() end
  calm = math.max(0, calm - dt)
  if (os.clock() - callStart) * 1000 > HEAVY_MS then calm = 500 end
  callStart = nil
end

function update()
  cached.key = nil -- settings changed
  render()
end

if isDesktop then onOpen() end
