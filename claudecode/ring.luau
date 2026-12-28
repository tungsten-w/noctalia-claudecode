--!nonstrict
-- Circular progress rings for the bar pill.
--
-- Noctalia's ui.* vocabulary has no arc primitive and barWidget has no drawing
-- surface, but both the bar (barWidget.setImage) and the panels (ui.image) load
-- images through an librsvg-backed loader. So a ring is an SVG we generate here,
-- write to the plugin data dir and hand back as a path.
--
-- SVG needs literal hex, so palette roles are resolved with noctalia.getColor
-- against the active theme, whatever its source. The ring_color /
-- ring_track_color settings and the hard fallbacks below only apply when a role
-- does not resolve, so the ring always draws.

local M = {}

-- Last-resort hexes when no palette resolves and no setting is configured.
-- Amber / red for the pace cues: those read the same in every theme.
local HARD_FALLBACK = {
  tertiary = "#D8A657",
  error = "#E06C75",
}
local FALLBACK_FILL = "#89B4FA"
local FALLBACK_TRACK = "#585B70"

-- Palette role -> hex. `fallback` is the configured color for this slot; a role
-- name there is resolved too, so "outline_variant" in a color setting keeps working.
function M.color(role, fallback, isTrack)
  if type(role) == "string" and role:match("^#%x%x%x%x%x%x$") then return role end
  local color = noctalia.getColor(role)
  if color then return color end
  if type(fallback) == "string" and fallback ~= "" then
    if fallback:sub(1, 1) == "#" then return fallback end
    local named = noctalia.getColor(fallback)
    if named then return named end
  end
  if HARD_FALLBACK[role] then return HARD_FALLBACK[role] end
  return isTrack and FALLBACK_TRACK or FALLBACK_FILL
end

-- ── svg ─────────────────────────────────────────────────────────────────────

local function num(v)
  return string.format("%.3f", v)
end

-- One ring: full-circle track plus an arc sweeping clockwise from 12 o'clock.
local function ringMarkup(cx, cy, r, lw, frac, track, fill)
  if r < lw then return "" end -- too small to read as a ring; skip it
  local parts = {
    `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="none" stroke="{track}" stroke-width="{num(lw)}"/>`,
  }
  if frac >= 0.999 then
    table.insert(parts, `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="none" stroke="{fill}" stroke-width="{num(lw)}"/>`)
  elseif frac > 0.001 then
    local angle = -math.pi / 2 + frac * 2 * math.pi
    local ex, ey = cx + r * math.cos(angle), cy + r * math.sin(angle)
    local large = frac > 0.5 and 1 or 0
    local d = `M {num(cx)} {num(cy - r)} A {num(r)} {num(r)} 0 {large} 1 {num(ex)} {num(ey)}`
    table.insert(parts, `<path d="{d}" fill="none" stroke="{fill}" stroke-width="{num(lw)}" stroke-linecap="round"/>`)
  end
  return table.concat(parts, "")
end

-- A pie inside the ring: a faint disc with a wedge sweeping clockwise from 12
-- o'clock. Full, it is a solid disc — the "week used up" dot.
local function pieMarkup(cx, cy, r, frac, color, opacity)
  if r < 1.5 then return "" end
  local parts = {
    `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="{color}" fill-opacity="0.18"/>`,
  }
  if frac >= 0.999 then
    table.insert(parts, `<circle cx="{num(cx)}" cy="{num(cy)}" r="{num(r)}" fill="{color}" fill-opacity="{num(opacity)}"/>`)
  elseif frac > 0.001 then
    local angle = -math.pi / 2 + frac * 2 * math.pi
    local ex, ey = cx + r * math.cos(angle), cy + r * math.sin(angle)
    local large = frac > 0.5 and 1 or 0
    local d = `M {num(cx)} {num(cy)} L {num(cx)} {num(cy - r)} A {num(r)} {num(r)} 0 {large} 1 {num(ex)} {num(ey)} Z`
    table.insert(parts, `<path d="{d}" fill="{color}" fill-opacity="{num(opacity)}"/>`)
  end
  return table.concat(parts, "")
end

local function buildSvg(size, lw, frac, track, fill, inner)
  local cx = size / 2
  return table.concat({
    `<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" viewBox="0 0 {size} {size}">`,
    ringMarkup(cx, cx, (size - lw) / 2, lw, frac, track, fill),
    -- 1 px of air between the ring's inner edge and the pie.
    inner and pieMarkup(cx, cx, size / 2 - lw - 1, inner.frac, inner.color, inner.opacity) or "",
    "</svg>",
  }, "")
end

-- ── public entry point ──────────────────────────────────────────────────────

local previous = {} -- last ring file written, per profile tag

-- One ring: `spec` is { frac = 0..1, role = palette role for the arc,
-- track = optional role for the empty part, inner = optional { frac, role, opacity } pie drawn in the middle }. Returns an
-- absolute path to a ready SVG, or nil when one cannot be written (the caller
-- falls back to the glyph pill).
function M.path(spec, opts)
  opts = opts or {}
  local size = math.floor(tonumber(opts.size) or 16)
  if size < 8 then size = 8 end
  local lw = tonumber(opts.thickness) or 3
  if lw > size / 4 then lw = size / 4 end
  if lw < 1 then lw = 1 end

  local frac = tonumber(spec.frac) or 0
  if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
  local track = M.color(spec.track or "surface_container", opts.trackColor, true)
  local fill = M.color(spec.role, opts.fillColor, false)
  local inner = nil
  if spec.inner then
    local f = tonumber(spec.inner.frac) or 0
    if f < 0 then f = 0 elseif f > 1 then f = 1 end
    inner = { frac = f, color = M.color(spec.inner.role, opts.fillColor, false), opacity = spec.inner.opacity or 1 }
  end

  local dir = noctalia.pluginDataDir()
  if dir == nil then return nil end
  -- One file per profile: pills showing different accounts must not share a ring.
  local tag = tostring(opts.profile or "default"):gsub("[^%w_-]", "_")
  local key = `{size}|{num(lw)}|{num(frac)}|{fill}|{track}`
  if inner then key = `{key}|{num(inner.frac)}|{inner.color}|{num(inner.opacity)}` end
  -- The file name follows the content: Noctalia's texture cache shares textures
  -- by path, so rewriting one name kept showing the first ring it loaded.
  local hash = 5381
  for i = 1, #key do hash = (hash * 33 + string.byte(key, i)) % 4294967296 end
  local path = `{dir}/pill-ring-{tag}-{string.format("%08x", hash)}.svg`
  if noctalia.fileExists(path) then
    return path
  end

  local ok = noctalia.writeFile(path, buildSvg(size, lw, frac, track, fill, inner))
  if not ok then return nil end
  local prev = previous[tag]
  if prev and prev ~= path then noctalia.removeFile(prev) end
  previous[tag] = path
  return path
end

return M
