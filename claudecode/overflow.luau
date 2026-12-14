--!nonstrict
-- A full gauge overflowing (port of tools/overflow-demo/index.html): the liquid
-- runs over the rim and down the outside, gathers into a drop under the gauge
-- that swells, necks and lets go into a puddle; at the first landing the glass
-- cracks and shards slide out, and some bubbles escape upward for good.
--
-- Plain path / circle / ellipse / polygon markup for librsvg, in the gauge's own
-- units (0..w × 0..h). Lengths come from the 88 px gauge the demo was tuned on and
-- are scaled by w / 88; times are in seconds.

local M = {}

local DROP_MAX = 1.6
local SHARDS = {
  { x = -10, y = 2, r = -20, p = "0,-4 5,-1 3,3 -3,2" },
  { x = -2, y = 6, r = 35, p = "0,-3 3,1 -2,2" },
  { x = 91, y = 1, r = 15, p = "-2,-5 4,-2 3,3 -4,2" },
  { x = 99, y = 5, r = -40, p = "0,-2.5 3,1 -1.5,2" },
  { x = 86, y = 8, r = 60, p = "-1,-2 2,0 0,2" },
}

local function num(v) return string.format("%.2f", v) end
local fmt = string.format
-- One "x y" pair per call: the film and the puddle are made of many points, built
-- every frame, and a script call has a CPU budget (see FRAME_BUDGET_MS in panel.luau).
local function pt(x, y) return fmt("%.1f %.1f", x, y) end
local function rnd(a, b) return a + math.random() * (b - a) end

-- Room the overflow needs around the gauge: sides, top, bottom. The sides stay
-- narrow so both gauges of a column still fit side by side.
function M.margins(w, _h)
  local s = w / 88
  return 16 * s, 30 * s, 34 * s
end

function M.new(w, h)
  local s, R = w / 88, w / 2
  local st = {
    w = w, h = h, s = s, R = R, LS = h - w, t = 0, reach = 0,
    bumps = { [-1] = {}, [1] = {} }, next = { [-1] = 0.4, [1] = 0.9 },
    drop = 0, pend = 0, rk = 9, falls = {}, ripples = {}, sparks = {}, air = {},
    puddle = 0, shardT = nil,
  }
  st.ARC = math.pi * R / 2
  st.TOT = 2 * st.ARC + st.LS
  st.FLOOR = h + 24 * s
  return st
end

-- Point on the outline at distance d from the top centre, side -1 left / +1 right,
-- with its outward normal.
local function edge(st, d, side)
  local R = st.R
  if d < st.ARC then
    local a = d / R
    return R + side * R * math.sin(a), R - R * math.cos(a), side * math.sin(a), -math.cos(a)
  end
  d -= st.ARC
  if d < st.LS then return R + side * R, R + d, side, 0 end
  d -= st.LS
  local a = math.min(d / R, math.pi / 2)
  return R + side * R * math.cos(a), R + st.LS + R * math.sin(a), side * math.cos(a), math.sin(a)
end

local function hang(st)
  local S, H = st.s, st.h
  local p = math.min(1, st.drop / DROP_MAX)
  local r = (1.2 + 2.6 * math.sqrt(p)) * S
  local k = math.max(0, (p - 0.55) / 0.45)
  local cy = H + r * (0.15 + 0.7 * p) + r * 1.5 * k * k
  local ny = H + math.max(0, cy - r * 0.75 - H) * 0.7
  return { r = r, cy = cy, w = r * (1 - 0.9 * k ^ 1.5), a = (6.5 - 1.5 * p) * S, ny = ny, L = cy - ny }
end

-- full: the liquid has reached the top (the overflow waits for the level to rise).
function M.step(st, dt, full)
  st.t += dt
  if not full then return end
  local S, R = st.s, st.R
  st.reach = math.min(st.TOT, st.reach + dt * (60 * S + st.reach * 0.9))
  local run = st.reach >= st.TOT
  for _, side in { -1, 1 } do
    if st.reach > 40 * S and st.t > st.next[side] then
      table.insert(st.bumps[side], { p = 0, v = rnd(30, 46) * S })
      st.next[side] = st.t + rnd(0.9, 1.7)
    end
    local keep = {}
    for _, b in st.bumps[side] do
      b.v += dt * 26 * S
      b.p += b.v * dt
      if b.p > math.min(st.reach, st.TOT) - 4 * S then
        if run then st.pend += 0.5 elseif b.p < st.reach then table.insert(keep, b) end
      else
        table.insert(keep, b)
      end
    end
    st.bumps[side] = keep
  end

  -- Liquid reaches the drop as a steady trickle, never in jumps.
  if run then
    local q = math.min(st.pend, dt * 0.9)
    st.pend -= q
    st.drop += q + dt * 0.1
  end
  st.rk += dt
  if st.drop >= DROP_MAX then
    local hg = hang(st)
    table.insert(st.falls, { y = hg.cy, v = 0, r = hg.r * 0.92, neck = math.max(0, hg.L - hg.r * 1.4), age = 0 })
    st.drop, st.rk = 0.35, 0
  end

  local falls = {}
  for _, d in st.falls do
    d.v += dt * 520 * S
    d.y += d.v * dt
    d.age += dt
    if d.y + d.r >= st.FLOOR - S then
      st.shardT = st.shardT or st.t
      table.insert(st.ripples, { a = 0 })
      st.puddle = math.min(1, st.puddle + 0.16)
      for _ = 1, 4 do
        table.insert(st.sparks, { x = R, y = st.FLOOR - 2 * S, vx = rnd(-46, 46) * S, vy = rnd(-80, -35) * S, life = 0.45 })
      end
    else
      table.insert(falls, d)
    end
  end
  st.falls = falls

  local ripples = {}
  for _, r in st.ripples do
    r.a += dt
    if r.a < 0.9 then table.insert(ripples, r) end
  end
  st.ripples = ripples

  local air = {}
  for _, b in st.air do
    b.y -= b.v * dt
    b.w += dt * 2.4
    if b.y > -36 * S then table.insert(air, b) end
  end
  st.air = air

  local sparks = {}
  for _, p in st.sparks do
    p.vy += dt * 300 * S
    p.x += p.vx * dt
    p.y += p.vy * dt
    p.life -= dt
    if p.life > 0 then table.insert(sparks, p) end
  end
  st.sparks = sparks
end

-- A bubble inside the full gauge reached the top at x: it either escapes into
-- the air for good or bursts into a few droplets.
function M.bubbleTop(st, x, size)
  local S = st.s
  if math.random() < 0.55 then
    table.insert(st.air, { x = st.R + (x - st.R) * 0.4, y = -6 * S, r = size / 2 * 1.7 + 0.6 * S, v = rnd(10, 18) * S, w = rnd(0, 6) })
  else
    for _ = 1, 3 do
      table.insert(st.sparks, { x = x, y = -4 * S, vx = rnd(-30, 30) * S, vy = rnd(-70, -30) * S, life = 0.45 })
    end
  end
end

-- ── markup ──────────────────────────────────────────────────────────────────

local function film(st, d, side)
  if d > st.reach then return 0 end
  local S, t = st.s, st.t
  local th = 1.3 + 3.4 * math.exp(-((d / (24 * S)) ^ 2))
    + 0.9 * math.sin(t * 3.1 + (d / S) * (0.14 + side * 0.05)) * math.exp(-((d / (34 * S)) ^ 2))
  if st.reach >= st.TOT then th += 1.4 * math.exp(-(((d - st.TOT) / (12 * S)) ^ 2)) end
  for _, b in st.bumps[side] do th += 2.3 * math.exp(-(((d - b.p) / (6 * S)) ^ 2)) end
  return th * S * math.min(1, (st.reach - d) / (10 * S) + 0.15)
end

-- One path all around the rim, so the two sides never leave a seam at the top.
local function filmPath(st)
  local top = math.min(st.reach, st.TOT)
  local outer, inner = { [-1] = {}, [1] = {} }, { [-1] = {}, [1] = {} }
  local d, step = 0, 2 * st.s
  while d <= top + step * 0.95 do
    local q = math.min(d, top)
    for _, side in { -1, 1 } do
      local x, y, nx, ny = edge(st, q, side)
      local th = film(st, q, side)
      table.insert(outer[side], pt(x + nx * th, y + ny * th))
      table.insert(inner[side], pt(x - nx * 0.8, y - ny * 0.8))
    end
    d += step
  end
  if #outer[1] < 2 then return nil end
  local pts = {}
  for i = #outer[-1], 1, -1 do table.insert(pts, outer[-1][i]) end
  for _, p in outer[1] do table.insert(pts, p) end
  for i = #inner[1], 1, -1 do table.insert(pts, inner[1][i]) end
  for _, p in inner[-1] do table.insert(pts, p) end
  return `M{table.concat(pts, " L")}Z`
end

-- Teardrop: round body centred at (cx, cy), tip L above the centre.
local function tear(cx, cy, r, L)
  local a = cy - L
  local b = a + (L - r) * 0.45
  return `M{num(cx)} {num(a)} C{num(cx + r * 0.3)} {num(b)} {num(cx + r)} {num(cy - r * 0.6)} {num(cx + r)} {num(cy)} `
    .. `A{num(r)} {num(r)} 0 0 1 {num(cx - r)} {num(cy)} C{num(cx - r)} {num(cy - r * 0.6)} {num(cx - r * 0.3)} {num(b)} {num(cx)} {num(a)}Z`
end

-- The hanging drop: wide base on the film, a neck that thins, the round body.
local function pendant(st, hg)
  local R, H, S = st.R, st.h, st.s
  local r, cy, w, a, ny = hg.r, hg.cy, hg.w, hg.a, hg.ny
  local m, q = (ny - H) * 0.5, (cy - ny) * 0.4
  return `M{num(R - a)} {num(H - S)} C{num(R - a * 0.4)} {num(H - 0.4 * S)} {num(R - w)} {num(ny - m)} {num(R - w)} {num(ny)} `
    .. `C{num(R - w)} {num(ny + q)} {num(R - r)} {num(cy - r * 0.55)} {num(R - r)} {num(cy)} `
    .. `A{num(r)} {num(r)} 0 0 0 {num(R + r)} {num(cy)} `
    .. `C{num(R + r)} {num(cy - r * 0.55)} {num(R + w)} {num(ny + q)} {num(R + w)} {num(ny)} `
    .. `C{num(R + w)} {num(ny - m)} {num(R + a * 0.4)} {num(H - 0.4 * S)} {num(R + a)} {num(H - S)}Z`
end

-- Drawn before the gauge: puddle, ripples, glass shards on the floor.
function M.under(st, col)
  local S, R, F, t = st.s, st.R, st.FLOOR, st.t
  local parts = {}
  if st.puddle > 0 then
    local rx = (10 + 30 * st.puddle) * S
    local ry = rx * 0.2
    local pts = {}
    for i = 0, 36 do
      local a = i / 36 * math.pi * 2
      local k = 1 + 0.05 * math.sin(a * 3 + t * 1.7) + 0.04 * math.sin(a * 5 - t * 1.3)
      table.insert(pts, pt(R + math.cos(a) * rx * k, F + math.sin(a) * ry * k))
    end
    table.insert(parts, `<path d="M{table.concat(pts, " L")}Z" fill="{col}"/>`)
    table.insert(parts, `<ellipse cx="{num(R - rx * 0.3)}" cy="{num(F - ry * 0.35)}" rx="{num(rx * 0.28)}" ry="{num(ry * 0.22)}" fill="#ffffff" fill-opacity="0.18"/>`)
  end
  for _, r in st.ripples do
    local rx = (8 + r.a * 60) * S
    table.insert(parts, `<ellipse cx="{num(R)}" cy="{num(F)}" rx="{num(rx)}" ry="{num(rx * 0.17)}" fill="none" stroke="{col}" stroke-width="{num(1.4 * S)}" stroke-opacity="{num(1 - r.a / 0.9)}"/>`)
  end
  if st.shardT then
    local k = math.min(1, (t - st.shardT) / 0.55)
    local e = 1 - (1 - k) ^ 3
    for i, g in SHARDS do
      local x = R + (g.x - 44) * S * e
      local y = F + (g.y * e - 9 * math.sin(math.pi * k)) * S
      local gl = 0.25 + 0.55 * math.max(0, math.sin(t * 1.6 + i * 1.9)) ^ 6
      table.insert(parts, `<g transform="translate({num(x)} {num(y)}) rotate({num(g.r * e * 2)}) scale({num(S)})">`
        .. `<polygon points="{g.p}" fill="#cfe6f5" fill-opacity="0.25" stroke="#e8f4ff" stroke-opacity="0.75" stroke-width="0.6" stroke-linejoin="round"/>`
        .. `<path d="M-1 -1 L1.5 0.5" stroke="#ffffff" stroke-width="0.7" stroke-linecap="round" stroke-opacity="{num(gl)}"/></g>`)
    end
  end
  return table.concat(parts)
end

-- Drawn over the gauge: crack, running film, drops, escaped bubbles, droplets.
function M.over(st, col)
  local S, R, H = st.s, st.R, st.h
  local parts = {}
  if st.shardT then
    table.insert(parts, `<g transform="scale({num(st.w / 88)} {num(H / 136)})"><path d="M74 116 L67 108 L70 101 L64 93 M67 108 L60 111 M70 101 L76 97" fill="none" stroke="#ffffff" stroke-width="0.8" stroke-linecap="round" stroke-linejoin="round" stroke-opacity="{num(0.45 * math.min(1, (st.t - st.shardT) * 4))}"/></g>`)
  end
  if st.reach > 0 then
    local d = filmPath(st)
    if d then table.insert(parts, `<path d="{d}" fill="{col}"/>`) end
  end
  if st.reach >= st.TOT then
    local hg = hang(st)
    local q = 1 - 0.3 * math.exp(-st.rk * 7) * math.cos(st.rk * 30)
    table.insert(parts, `<path transform="translate({num(R)} {num(H)}) scale({num(1 + (1 - q) * 0.5)} {num(q)}) translate({num(-R)} {num(-H)})" d="{pendant(st, hg)}" fill="{col}"/>`)
  end
  for _, d in st.falls do
    local L = d.r * (1.4 + math.min(0.5, d.v / (700 * S))) + math.max(0, d.neck - d.age * 60 * S)
    table.insert(parts, `<path d="{tear(R, d.y, d.r, L)}" fill="{col}"/>`)
    local op = math.max(0, 1 - d.age * 5)
    if op > 0 then
      table.insert(parts, `<circle cx="{num(R)}" cy="{num(d.y - L - (2.5 + d.age * 12) * S)}" r="{num(d.r * 0.3)}" fill="{col}" fill-opacity="{num(op)}"/>`)
    end
  end
  for _, b in st.air do
    local x = b.x + math.sin(b.w) * 3 * S
    local op = math.min(1, (b.y + 36 * S) / (14 * S))
    table.insert(parts, `<circle cx="{num(x)}" cy="{num(b.y)}" r="{num(b.r)}" fill="{col}" fill-opacity="{num(0.2 * op)}" stroke="#ffffff" stroke-width="{num(0.9 * S)}" stroke-opacity="{num(0.55 * op)}"/>`)
    table.insert(parts, `<circle cx="{num(x - b.r * 0.35)}" cy="{num(b.y - b.r * 0.35)}" r="{num(b.r * 0.3)}" fill="#ffffff" fill-opacity="{num(0.6 * op)}"/>`)
  end
  for _, p in st.sparks do
    table.insert(parts, `<circle cx="{num(p.x)}" cy="{num(p.y)}" r="{num(1.3 * S)}" fill="{col}" fill-opacity="{num(math.min(1, p.life * 3))}"/>`)
  end
  return table.concat(parts)
end

return M
