-- Claude Code Usage — headless service (data owner).
--
-- Runs get-claude-usage (with --json) on the configured interval, decodes the
-- result, and publishes it to the plugin's shared state so the bar widget and the
-- desktop widget can mirror it without each shelling out. Mirrors the
-- service-owns-logic pattern of the screen_recorder plugin.
--
--   noctalia.state.set("usage", <table>)   -- the parsed usage object
--   noctalia.state.set("status", {...})     -- loading / ready / error + availability
--   noctalia.state.set("tools", <table>)    -- Codex, OpenCode, Antigravity, from get-tools-usage
--   noctalia.state.set("switch", {...})     -- account switch: busy, error, profile
--
-- Drive a manual refresh from the shell:
--   noctalia msg plugin tungsten/claudecode:service all refresh
-- and a remote sync right away (otherwise every sync_interval minutes):
--   noctalia msg plugin tungsten/claudecode:service all sync
-- and to put Claude Code on the other account:
--   noctalia msg plugin tungsten/claudecode:service all switch

local shared = require("./shared.luau")
local scriptPath = `{noctalia.pluginDir()}/get-claude-usage`
local depsOk = noctalia.commandExists("jq") and noctalia.commandExists("curl")
-- runAsync kills the process after 5 s unless told otherwise; a large Claude Code
-- history takes longer than that to scan. 60 s is the host's maximum.
local FETCH_TIMEOUT_MS = 60000
local fetching = false
local fetchAgain = false -- the account changed during a fetch: its result is already old
local started = false

-- Remote sync (claude-usage-sync): pulls other machines' transcripts over SSH into
-- ~/.ccs/instances/<name>. It runs detached (setsid) because a first sync can outlast
-- runAsync's 60 s cap; the script asks this service to refresh when it is done.
local syncPath = `{noctalia.pluginDir()}/claude-usage-sync`
local home = noctalia.getenv("HOME") or ""
local cacheHome = noctalia.getenv("XDG_CACHE_HOME") or `{home}/.cache`
local configHome = noctalia.getenv("XDG_CONFIG_HOME") or `{home}/.config`
local legacyHostsFile = `{configHome}/claude-usage-sync/hosts`
local lastSync = 0

local function publishStatus(state, message)
  noctalia.state.set("status", { state = state, available = depsOk, message = message or "" })
end

-- refresh_interval is in minutes (2–15); convert to the update() cadence in ms.
local function intervalMs()
  local mins = noctalia.getConfig("refresh_interval")
  if type(mins) ~= "number" or mins < 1 then
    mins = 2
  end
  return math.floor(mins * 60000)
end

local function shq(s: string): string
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local function configString(key): string
  local v = noctalia.getConfig(key)
  if type(v) ~= "string" then
    return ""
  end
  return (string.gsub(v, "^%s+", ""):gsub("%s+$", ""))
end

-- Sends the totals to clawd-office's Usage page (office-export, over SSH). The file is
-- replaced in one move, and only by complete JSON.
local pushing = false
local function pushOffice()
  local host = configString("office_host")
  if pushing or host == "" then
    return
  end
  local accounts = {}
  for _, side in { "left", "right" } do
    local profile, label = configString(side .. "_profile"), configString(side .. "_label")
    if profile ~= "" then
      table.insert(accounts, `{profile}={label ~= "" and label or profile}`)
    end
  end
  local key = configString("ssh_key")
  local cmd = `python3 {shq(noctalia.pluginDir() .. "/office-export")} --accounts {shq(table.concat(accounts, ","))} --hosts {shq(configString("remote_hosts"))}`
    .. ` | ssh -o BatchMode=yes -o ConnectTimeout=6 {key ~= "" and "-i " .. shq((string.gsub(key, "^~", home))) or ""} {shq(host)}`
    .. ` 'f=$HOME/.config/clawd-office/usage.json; cat >"$f.tmp" && tail -c1 "$f.tmp" | grep -q "}" && mv "$f.tmp" "$f"'`
  pushing = noctalia.runAsync(cmd, function(result)
    pushing = false
    if type(result) ~= "table" or result.exitCode ~= 0 then
      noctalia.log("claudecode: could not send the usage to clawd-office")
    end
  end, FETCH_TIMEOUT_MS) == true
end

local fetch
fetch = function()
  if fetching then
    return
  end
  if not depsOk then
    publishStatus("error", "jq and curl are required")
    return
  end

  fetching = true
  publishStatus("loading")

  local launched = noctalia.runAsync(`bash '{scriptPath}' --json`, function(result)
    fetching = false
    if fetchAgain then
      fetchAgain = false
      fetch()
      return
    end

    if type(result) ~= "table" or result.success == false or result.exitCode ~= 0 then
      noctalia.log("claudecode: get-claude-usage failed")
      publishStatus("error", "Fetch failed")
      return
    end

    local data = noctalia.json.decode(result.stdout or "")
    if type(data) ~= "table" then
      noctalia.log("claudecode: could not decode JSON output")
      publishStatus("error", "Bad data")
      return
    end

    noctalia.state.set("usage", data)
    publishStatus("ready")
    pushOffice()
  end, FETCH_TIMEOUT_MS)

  if not launched then
    fetching = false
    publishStatus("error", "Could not launch get-claude-usage")
  end
end

-- Codex, OpenCode and Antigravity usage (state "tools"), for the panel's other tabs. Its own script and
-- its own state: with none of them, or no python3, the Claude side is unaffected.
local toolsPath = `{noctalia.pluginDir()}/get-tools-usage`
local fetchingTools = false

local function fetchTools()
  if fetchingTools then
    return
  end
  if not noctalia.commandExists("python3") then
    noctalia.state.set("tools", { error = "python3" })
    return
  end
  fetchingTools = noctalia.runAsync(`python3 '{toolsPath}'`, function(result)
    fetchingTools = false
    local data = type(result) == "table" and result.exitCode == 0 and noctalia.json.decode(result.stdout or "")
    if type(data) == "table" then
      noctalia.state.set("tools", data)
    else
      noctalia.log("claudecode: get-tools-usage failed")
      if noctalia.state.get("tools") == nil then
        noctalia.state.set("tools", { error = "failed" })
      end
    end
  end, FETCH_TIMEOUT_MS) == true
end

-- Puts ~/.claude on the account of a profile (claude-account moves the login).
local switching = false
local function switchAccount(profile)
  if switching or type(profile) ~= "string" or profile == "" then
    return
  end
  local cmd = `bash {shq(noctalia.pluginDir() .. "/claude-account")} use {shq(profile)}`
  switching = noctalia.runAsync(cmd, function(result)
    switching = false
    local ok = type(result) == "table" and result.exitCode == 0
    local reason = not ok and string.match(type(result) == "table" and result.stderr or "", "(%a[%a_]*)%s*$") or nil
    if not ok then
      noctalia.log(`claudecode: claude-account use {profile} failed ({reason or "?"})`)
    end
    noctalia.state.set("switch", { busy = false, profile = profile, error = not ok and (reason or "failed") or nil })
    if ok then
      if fetching then fetchAgain = true else fetch() end
    end
  end, FETCH_TIMEOUT_MS) == true
  noctalia.state.set("switch", { busy = switching, profile = profile, error = not switching and "failed" or nil })
end

-- Launches claude-usage-sync when hosts are configured (setting, or the legacy
-- ~/.config/claude-usage-sync/hosts file). force skips the interval check.
local function sync(force: boolean?)
  local hosts = configString("remote_hosts")
  if hosts == "" and not noctalia.fileExists(legacyHostsFile) then
    return
  end
  local mins = noctalia.getConfig("sync_interval")
  if type(mins) ~= "number" or mins < 5 then
    mins = 15
  end
  local now = os.time()
  if not force and now - lastSync < mins * 60 then
    return
  end
  lastSync = now

  local env = ""
  if hosts ~= "" then
    env ..= `CLAUDE_USAGE_HOSTS={shq(hosts)} `
  end
  local key = configString("ssh_key")
  if key ~= "" then
    env ..= `CLAUDE_USAGE_SSH_KEY={shq(key)} `
  end
  local log = `{cacheHome}/noctalia-claudecode/sync.log`
  local cmd = `mkdir -p {shq(cacheHome .. "/noctalia-claudecode")} && `
    .. `{env}setsid -f bash {shq(syncPath)} >{shq(log)} 2>&1 </dev/null`
  if not noctalia.runAsync(`bash -c {shq(cmd)}`, function(_) end) then
    noctalia.log("claudecode: could not launch claude-usage-sync")
  end
end

-- update() fires immediately at load and then on the interval — that gives us the
-- DMS "refresh on start, then every N minutes" behavior for free.
function update()
  noctalia.setUpdateInterval(intervalMs())
  if not started then
    started = true
    if not depsOk then
      publishStatus("error", "jq and curl are required")
    end
  end
  sync(false)
  fetch()
  fetchTools()
end

-- The bar widget bumps this nonce on click to force an out-of-band refresh.
noctalia.state.watch("refresh_nonce", function()
  fetch()
  fetchTools()
end)

noctalia.state.watch("switch_request", function(request)
  if type(request) == "table" then
    switchAccount(request.profile)
  end
end)

function onIpc(event)
  if event == "refresh" then
    fetch()
    fetchTools()
  elseif event == "sync" then
    sync(true)
  elseif event == "switch" then
    local profiles = { configString("left_profile"), configString("right_profile") }
    local _, target = shared.accountSwitch(noctalia.state.get("usage"), profiles[1], profiles[2])
    if target then
      switchAccount(profiles[target])
    end
  end
end
