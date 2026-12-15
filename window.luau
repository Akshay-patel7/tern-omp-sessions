--!nonstrict
-- omp Sessions: one panel listing every running omp session in this window,
-- grouped by what each needs from you. Click a row to go to that session.
--
-- Tern panes belong to one tab, so the panel follows you: whenever another tab
-- is shown it moves there, full height on the left. The follow and sizing
-- approach is adapted from Overseer (github.com/mmnavarr/overseer, MIT).
--
-- Tern gives each window callback 50 ms, cx calls included, and pauses a hook
-- that runs over. Event handlers therefore only queue work (`soon`); following
-- and drawing run in separate timer callbacks.

local ui = tern.ui

local TITLE = "omp Sessions"
local ABOUT = "Every running omp session in this window, grouped by state. Click a row to go to it."
local OWNER = tern.plugin.id
local DEFAULT_SHARE = 0.22
local IDLE_REFRESH_MS = 30000

-- The panel's share of the tab's width; the width you leave it at travels with it.
local share = tonumber(tern.kv.get("panel-share")) or DEFAULT_SHARE
-- Whether you want the panel shown; it comes back after vanishing with its tab.
local wantPanel = tern.kv.get("panel-open") == true
-- The tab the panel was last pinned in, to tell a closed panel from a closed tab.
local panelTab = nil
local slotPane = nil
-- The pane and signature of the last view sent, to skip identical redraws.
local renderedPane, renderedSig = nil, nil
-- Per agent pane (keyed by its id as a string): when its state last changed
-- (os.time() seconds) and how its last turn ended ("done" or "failed"). Kept
-- in kv so a reload or restart doesn't reset every timer. An agent the plugin
-- hasn't seen change state yet has no mark, and its row no timer.
local MARKS_KEY = "agents"
local marks = tern.kv.get(MARKS_KEY)
if type(marks) ~= "table" then marks = {} end

local function paneKey(pane)
	return string.format("%.0f", pane)
end

local function saveMarks()
	tern.kv.set(MARKS_KEY, marks)
end

local function setWant(want)
	wantPanel = want
	tern.kv.set("panel-open", want)
end

local function warn(label, err)
	tern.log.warn("omp Sessions: " .. label .. ": " .. tostring(err))
end

-- Text as one trimmed line of at most `max` characters, or nil when empty.
local function oneLine(text, max)
	if type(text) ~= "string" then return nil end
	text = string.match((string.gsub(text, "%s+", " ")), "^%s*(.-)%s*$")
	if text == "" then return nil end
	local length = utf8.len(text)
	if length and length > max then
		text = string.sub(text, 1, (utf8.offset(text, max + 1) or (#text + 1)) - 1) .. "…"
	end
	return text
end

local function basename(path)
	if type(path) ~= "string" then return nil end
	return string.match(path, "([^/]+)/*$")
end

local function str(value)
	return if type(value) == "string" and value ~= "" then value else nil
end

-- Tree helpers over cx.session:layout(tab).root: leaves are {pane}, splits
-- {split = "right" | "down", ratio, [1], [2]}.
local function hasPane(tree, pane)
	if not tree then return false end
	if tree.pane then return tree.pane == pane end
	return hasPane(tree[1], pane) or hasPane(tree[2], pane)
end

-- The left/top-most leaf other than `skip`.
local function firstLeaf(tree, skip)
	if not tree then return nil end
	if tree.pane then return if tree.pane == skip then nil else tree.pane end
	return firstLeaf(tree[1], skip) or firstLeaf(tree[2], skip)
end

-- The pane's share of the tab's width while it sits on the left edge, else nil.
-- A split's `ratio` is its first (left) child's share.
local function leftShare(cx, tab, pane)
	local layout = cx.session:layout(tab)
	local node = layout and layout.root
	local result = 1
	while node and not node.pane do
		if node.split == "right" then
			if not hasPane(node[1], pane) then return nil end
			result *= node.ratio
			node = node[1]
		elseif hasPane(node[1], pane) then
			node = node[1]
		else
			node = node[2]
		end
	end
	if node and node.pane == pane then return result end
	return nil
end

-- Tern resizes in cells, and a hidden tab's cells differ from the shown one's,
-- so steer by the ratio: step, see how far it moved, correct.
local function sizeTo(cx, tab, pane, want)
	local current = leftShare(cx, tab, pane)
	local step = if current then math.floor((want - current) * 180 + 0.5) else 0
	for _ = 1, 8 do
		if not current or math.abs(current - want) < 0.005 or step == 0 then return end
		cx.layout:resize(pane, "right", step)
		local after = leftShare(cx, tab, pane)
		if not after or after == current then return end
		step = math.floor((want - after) * step / (after - current) + 0.5)
		current = after
	end
end

local function shownTab(cx)
	local focused = cx.session:focused()
	return focused and cx.session:tab_of(focused)
end

-- A Workplane's tab is a plane of sheets: the panel would land on it as one.
local function ownTab(cx, tab)
	for _, pane in cx.session:panes() do
		if pane.tab == tab and pane.kind == "workplane" then return true end
	end
	return false
end

-- The window's one panel. Adopts what a reload left open and closes extras.
local function slot(cx)
	if slotPane and not cx.session:pane(slotPane) then slotPane = nil end
	local found = {}
	for _, canvas in cx.canvas:list() do
		if canvas.owner == OWNER and canvas.title == TITLE and cx.session:pane(canvas.pane) then
			table.insert(found, canvas.pane)
		end
	end
	slotPane = slotPane or found[1]
	for _, pane in found do
		if pane ~= slotPane then cx.layout:close(pane) end
	end
	return slotPane
end

-- Recent omp sessions on disk, newest first: { id, path, title, cwd, mtime }.
-- omp writes each session to ~/.omp/agent/sessions/<folder>/<time>_<id>.jsonl
-- and keeps its title on the first line (padded, so it can be rewritten in
-- place) and its id and folder on the session line after it. A session whose
-- title no open pane shows is listed under Closed, to reopen with --resume.
local HISTORY_DAYS = 7
local HISTORY_SHOWN = 40
local HISTORY_REFRESH_MS = 60000
local history = {}
local scanning, scanPending, lastScan = false, false, -math.huge

-- Sessions you set aside to come back to: omp session id → when you marked
-- it (os.time()). A mark follows the session, not its tab: it stays when the
-- tab closes, and the session is read from disk however old it gets.
local LATER_KEY = "later"
local later = tern.kv.get(LATER_KEY)
if type(later) ~= "table" then later = {} end

local function setLater(id, on)
	later[id] = if on then os.time() else nil
	tern.kv.set(LATER_KEY, later)
end

-- Prints `mtime<TAB>path<TAB>line 1<TAB>line 2` per session file changed in
-- the last $2 days, newest first, then the same for the files of the session
-- ids after it (the Later ones, however old). JSON lines carry no raw tabs or
-- newlines.
local SCAN = [[
dir=$1
days=$2
shift 2
[ -d "$dir" ] || exit 0
tab=$(printf '\t')
emit() {
  while IFS="$tab" read -r mtime file; do
    printf '%s\t%s\t' "$mtime" "$file"
    head -n 2 "$file" | tr '\n' '\t'
    printf '\n'
  done
}
find "$dir" -maxdepth 2 -name '*.jsonl' -mtime "-$days" -exec stat -f "%m${tab}%N" {} + 2>/dev/null \
  | sort -rn | head -n 300 | emit
for id in "$@"; do
  find "$dir" -maxdepth 2 -name "*_$id.jsonl" -exec stat -f "%m${tab}%N" {} + 2>/dev/null | emit
done
]]

local function parseHistory(stdout)
	local list = {}
	local seen = {}
	for line in string.gmatch(stdout, "[^\n]+") do
		local fields = string.split(line, "\t")
		local mtime, path = tonumber(fields[1]), str(fields[2])
		local title, id, cwd
		for i = 3, 4 do
			local raw = fields[i]
			if raw and raw ~= "" then
				local ok, entry = pcall(tern.json.decode, raw)
				if ok and type(entry) == "table" then
					if entry.type == "title" then
						title = oneLine(entry.title, 200)
					elseif entry.type == "session" then
						id, cwd = str(entry.id), str(entry.cwd)
					end
				end
			end
		end
		-- Untitled sessions are ones closed before omp named them: nothing to go back to.
		if mtime and path and id and title and not seen[id] then
			seen[id] = true
			table.insert(list, { id = id, path = path, title = title, cwd = cwd, mtime = mtime })
		end
	end
	table.sort(list, function(a, b) return a.mtime > b.mtime end)
	return list
end

local soon -- defined below; a finished scan redraws

local function scan()
	-- A new title can arrive after the running scan already read that file.
	if scanning then
		scanPending = true
		return
	end
	local home = tern.getenv("HOME")
	if not home then return end
	scanning, lastScan = true, tern.now()
	local argv = { "/bin/sh", "-c", SCAN, "sh", home .. "/.omp/agent/sessions", tostring(HISTORY_DAYS) }
	for id in later do
		-- Ids go into a find pattern: omp's are UUIDs, so anything else is skipped.
		if string.match(id, "^[%w%-]+$") then table.insert(argv, id) end
	end
	local ok, err = pcall(tern.process.run, argv, { timeout_ms = 10000 }, function(result, _cx)
		scanning = false
		if result.status == 0 then
			local parsed, list = pcall(parseHistory, result.stdout)
			if parsed then history = list else warn("parse sessions", list) end
		else
			warn("scan sessions", result.stderr)
		end
		if scanPending then
			scanPending = false
			scan()
		end
		soon()
	end)
	if not ok then
		scanning = false
		warn("scan sessions", err)
	end
end

local function ago(seconds)
	if seconds < 60 then return "just now" end
	if seconds < 3600 then return math.floor(seconds / 60) .. "m ago" end
	if seconds < 86400 then return math.floor(seconds / 3600) .. "h ago" end
	return math.floor(seconds / 86400) .. "d ago"
end

-- The pane focused last outside the panel (see model).
local lastFocused = nil

-- omp session ids by title, from the history: how an open pane is matched to
-- its session file.
local function idsByTitle()
	local ids = {}
	for _, entry in history do ids[entry.title] = entry.id end
	return ids
end

-- Rows for every live omp agent in the window (every session included), the
-- recent sessions on disk that no open pane shows, and the Later ones of those.
local function model(cx)
	local titleIds = idsByTitle()
	local tabs = {}
	for _, tab in cx.session:tabs() do tabs[tab.id] = tab end
	local sessionNames, sessionCount = {}, 0
	for _, session in cx.session:sessions() do
		sessionNames[session.id] = session.name
		sessionCount += 1
	end
	-- The session you're on is the pane focused last outside the panel: a
	-- press on the panel focuses it, and must not change the view mid-click.
	local focused = cx.session:focused()
	if focused and focused ~= slotPane then lastFocused = focused end
	local rows = {}
	local live = {}
	local openTitles = {}
	for _, agent in cx.agents:list() do
		if agent.state ~= "exited" then
			local key = paneKey(agent.pane)
			local mark = marks[key]
			live[key] = true
			local info = cx.session:pane(agent.pane)
			local cwd = str(agent.cwd) or (info and str(info.cwd)) or ""
			local fullTitle = info and oneLine(info.title, 200)
			if fullTitle then openTitles[fullTitle] = true end
			local title = info and oneLine(info.title, 80)
			local untitled = not title or title == "omp"
			if untitled then title = basename(cwd) or "omp" end
			local said = oneLine(agent.last_message, 240)
			local tab = info and info.tab and tabs[info.tab]
			local id = fullTitle and titleIds[fullTitle]
			table.insert(rows, {
				pane = agent.pane,
				id = id,
				later = id and later[id],
				title = title,
				state = agent.state,
				result = mark and mark.result,
				folder = basename(cwd),
				said = said,
				-- No prompt yet: omp names a session after its first reply.
				fresh = untitled and not said and agent.state ~= "working" and agent.state ~= "waiting_input",
				session = if sessionCount > 1 and tab then sessionNames[tab.session] else nil,
				parked = info ~= nil and info.parked == true,
				here = agent.pane == lastFocused,
				since = mark and mark.since,
			})
		end
	end
	-- Forget marks of agents that are gone.
	local pruned = false
	for key in marks do
		if not live[key] then
			marks[key] = nil
			pruned = true
		end
	end
	if pruned then saveMarks() end
	local closed, laterClosed, hidden = {}, {}, 0
	local oldest = os.time() - HISTORY_DAYS * 86400
	for _, entry in history do
		if not openTitles[entry.title] then
			local row = {
				id = entry.id, title = entry.title, folder = basename(entry.cwd), mtime = entry.mtime,
				later = later[entry.id],
			}
			if row.later then
				table.insert(laterClosed, row)
			elseif entry.mtime < oldest then
				-- Read only because it was Later until a moment ago.
			elseif #closed < HISTORY_SHOWN then
				table.insert(closed, row)
			else
				hidden += 1
			end
		end
	end
	return { open = rows, closed = closed, laterClosed = laterClosed, hidden = hidden }
end

local GROUPS = {
	{ key = "waiting", head = "Needs you", oldestFirst = true },
	{ key = "working", head = "Working", oldestFirst = true },
	{ key = "new", head = "New", oldestFirst = false },
	{ key = "idle", head = "Idle", oldestFirst = false },
}

local function groupOf(row)
	if row.state == "waiting_input" then return "waiting" end
	if row.state == "working" then return "working" end
	if row.fresh then return "new" end
	return "idle"
end

local function with(node, props)
	local p = node.p or {}
	for k, v in props do p[k] = v end
	node.p = p
	return node
end

-- The row menu's Later toggle.
local function laterItem(row)
	if row.later then return { id = "unlater=" .. row.id, label = "Back to active" } end
	return { id = "later=" .. row.id, label = "Save for later" }
end

local function agentRow(row, now, showFolder)
	local elapsed = row.since and math.max(0, now - row.since) * 1000
	local status, stats
	if row.fresh then
		status = "idle"
	elseif row.state == "working" then
		status, stats = "running", elapsed and { age = elapsed }
	elseif row.state == "waiting_input" then
		status, stats = "pending", elapsed and { age = elapsed }
	else
		status = if row.result == "failed" then "failed" elseif row.result == "done" then "done" else "idle"
		stats = elapsed and { took = elapsed }
	end
	-- One badge (styles.css draws it as a quiet line of its own): where the
	-- session runs, when that isn't the folder every session shares.
	local where = {}
	if row.folder and showFolder then table.insert(where, row.folder) end
	if row.session then table.insert(where, row.session) end
	if row.parked then table.insert(where, "parked") end
	local go = "go=" .. string.format("%.0f", row.pane)
	local menu = { { id = go, label = "Go to session", icon = "arrow-right" } }
	-- A session omp hasn't saved under a title yet has no id to mark.
	if row.id then
		table.insert(menu, "-")
		table.insert(menu, laterItem(row))
	end
	-- Closing ends omp's process, so it is offered only between turns; the
	-- row lands in Closed and reopens with --resume. A blank session has
	-- nothing to resume, so it just closes.
	if row.state ~= "working" and row.state ~= "waiting_input" then
		if not row.id then table.insert(menu, "-") end
		table.insert(menu, {
			id = "close=" .. string.format("%.0f", row.pane),
			label = if row.fresh then "Close session" else "Move to closed",
		})
	end
	local role = if row.here then "omp-sessions.here" elseif row.fresh then "omp-sessions.fresh" else "omp-sessions.row"
	return ui.node("agent", {
		key = string.format("%.0f", row.pane),
		role = role,
		name = if row.fresh then "New session" else row.title,
		badges = if #where > 0 then { { text = table.concat(where, " · ") } } else nil,
		task = if row.fresh then "Ready for a prompt" else row.said,
		status = status,
		stats = stats,
		actions = { click = go, menu = menu },
	})
end

local function closedRow(row, now, showFolder)
	local resume = "resume=" .. row.id
	local where = { ago(math.max(0, now - row.mtime)) }
	if row.folder and showFolder then table.insert(where, 1, row.folder) end
	-- In Later, open and closed sessions mix: say which this is.
	if row.later then table.insert(where, 1, "closed") end
	return ui.node("agent", {
		key = row.id,
		role = "omp-sessions.closed",
		name = row.title,
		badges = { { text = table.concat(where, " · ") } },
		status = "idle",
		actions = { click = resume, menu = {
			{ id = resume, label = "Reopen in a new tab", icon = "arrow-right" },
			"-",
			laterItem(row),
		} },
	})
end

-- Section heads: a small caps label and its count (styles.css).
local function sectionHead(label, count)
	return { ui.span(label), ui.span(tostring(count), "num") }
end

-- The folder every listed session runs in, or nil when they differ.
local function sharedFolder(data)
	local shared = nil
	for _, list in { data.open, data.closed, data.laterClosed } do
		for _, row in list do
			if not row.folder then return nil end
			if shared and shared ~= row.folder then return nil end
			shared = row.folder
		end
	end
	return shared
end

local function header(data, shared)
	local live, fresh = 0, 0
	local saved = #data.laterClosed
	for _, row in data.open do
		if row.later then saved += 1 end
		if row.fresh then fresh += 1 else live += 1 end
	end
	local summary = if live == 1 then "1 open" else live .. " open"
	if fresh > 0 then summary ..= " · " .. fresh .. " new" end
	if saved > 0 then summary ..= " · " .. saved .. " for later" end
	local sub = if shared then shared .. " · " .. summary else summary
	return ui.node("col", { key = "header", role = "omp-sessions.header", gap = "none" }, {
		with(ui.text({ ui.span("Sessions") }), { role = "omp-sessions.title" }),
		with(ui.text({ ui.span(sub) }), { role = "omp-sessions.subtitle" }),
	})
end

local function render(data, now)
	local buckets = { waiting = {}, working = {}, idle = {}, new = {} }
	local saved = {}
	for _, row in data.open do
		if row.later then
			table.insert(saved, row)
		else
			table.insert(buckets[groupOf(row)], row)
		end
	end
	for _, row in data.laterClosed do table.insert(saved, row) end
	local shared = sharedFolder(data)
	local showFolder = shared == nil
	local sections = { header(data, shared) }
	for _, group in GROUPS do
		local list = buckets[group.key]
		if #list > 0 then
			table.sort(list, function(a, b)
				-- Unknown change times sort as the oldest.
				local x, y = a.since or 0, b.since or 0
				if x == y then return a.pane < b.pane end
				if group.oldestFirst then return x < y end
				return x > y
			end)
			local nodes = {}
			for _, row in list do table.insert(nodes, agentRow(row, now, showFolder)) end
			table.insert(sections, with(ui.section(sectionHead(group.head, #list), {
				ui.node("col", { gap = "none" }, nodes),
			}), { key = group.key, collapsible = true, role = "omp-sessions.group" }))
		end
	end
	-- Later: what you set aside, open or closed, most recently saved first.
	if #saved > 0 then
		table.sort(saved, function(a, b)
			if a.later == b.later then return a.title < b.title end
			return a.later > b.later
		end)
		local nodes = {}
		for _, row in saved do
			table.insert(nodes, if row.pane then agentRow(row, now, showFolder) else closedRow(row, now, showFolder))
		end
		table.insert(sections, with(ui.section(sectionHead("Later", #saved), {
			ui.node("col", { gap = "none" }, nodes),
		}), { key = "later", collapsible = true, role = "omp-sessions.group" }))
	end
	if #data.closed > 0 then
		local nodes = {}
		for _, row in data.closed do table.insert(nodes, closedRow(row, now, showFolder)) end
		if data.hidden > 0 then table.insert(nodes, ui.overflow(data.hidden)) end
		table.insert(sections, with(ui.section(sectionHead("Closed", #data.closed + data.hidden), {
			ui.node("col", { gap = "none" }, nodes),
		}), { key = "closed", collapsible = true, role = "omp-sessions.closedGroup" }))
	end
	if #sections == 1 then
		table.insert(sections, with(ui.text({ ui.span("No omp sessions in the last " .. HISTORY_DAYS .. " days.") }), {
			role = "omp-sessions.empty",
		}))
	end
	return with(ui.col(sections), { role = "omp-sessions.panel" })
end

-- Timers and "ago" only move when the view is sent again, so the signature changes once a minute.
local function signature(data, now)
	return tern.json.encode(data) .. "|" .. math.floor(now / 60)
end

local function draw(cx)
	local pane = slot(cx)
	if not pane then return end
	-- A just-opened canvas only accepts updates once canvas:list() reports it.
	local ready = false
	for _, canvas in cx.canvas:list() do
		if canvas.pane == pane then ready = true end
	end
	if not ready then return end
	local data = model(cx)
	local now = os.time()
	local sig = signature(data, now)
	if renderedPane == pane and renderedSig == sig then return end
	cx.canvas:set(pane, { view = render(data, now) })
	renderedPane, renderedSig = pane, sig
end

-- Moves the panel into `tab`, left of everything, unless it is already there.
local function pin(cx, tab)
	local pane = slot(cx)
	if not pane then return end
	local layout = cx.session:layout(tab)
	if not layout then return end
	local from = cx.session:tab_of(pane)
	if from == tab and firstLeaf(layout.root) == pane then
		panelTab = tab
		return
	end
	local target = firstLeaf(layout.root, pane)
	if not target then return end
	if from then
		local current = leftShare(cx, from, pane)
		if current and math.abs(current - share) > 0.01 then
			share = math.clamp(current, 0.12, 0.5)
			tern.kv.set("panel-share", share)
		end
	end
	if from ~= tab then
		if from then
			cx.layout:move_to_tab(pane, tab, { focus = false })
		else
			cx.layout:unpark(pane, { focus = false })
		end
	end
	cx.layout:move(pane, target, "left", { focus = false })
	sizeTo(cx, tab, pane, share)
	panelTab = tab
end

local function openPanel(cx, tab)
	local data = model(cx)
	local now = os.time()
	local spec = { title = TITLE, about = ABOUT, view = render(data, now), how = "beside", focus = false }
	local layout = tab and cx.session:layout(tab)
	local target = layout and firstLeaf(layout.root)
	if target then
		spec.target, spec.dir, spec.ratio = target, "left", share
	end
	local pane, err = cx.canvas:open(spec)
	if not pane then
		cx:toast("error", "Couldn't open omp Sessions", err)
		return nil
	end
	slotPane, panelTab = pane, tab
	renderedPane, renderedSig = pane, signature(data, now)
	-- `ratio` is a share of the split it opened in, which may be one column of the tab.
	if tab then sizeTo(cx, tab, pane, share) end
	return pane
end

-- Keeps the panel in the shown tab. Runs after every tab, pane and focus change.
local function follow(cx)
	local tab = shownTab(cx)
	if not tab or ownTab(cx, tab) then return end
	local pane = slot(cx)
	if not pane then
		if not wantPanel then return end
		-- Gone while its tab remains: you closed it. Gone with its tab: bring it back here.
		if panelTab then
			for _, info in cx.session:tabs() do
				if info.id == panelTab then
					setWant(false)
					panelTab = nil
					return
				end
			end
		end
		openPanel(cx, tab)
		return
	end
	-- A panel opened before a reload is one you want.
	if not wantPanel then setWant(true) end
	-- Alone in the shown tab: its last other pane just closed. Park it so the
	-- tab closes as Tern would have; the tab shown next takes the panel.
	if cx.session:tab_of(pane) == tab then
		local layout = cx.session:layout(tab)
		if layout and not firstLeaf(layout.root, pane) then
			cx.layout:park(pane)
			return
		end
	end
	pin(cx, tab)
end

-- Event handlers only queue this: following and drawing each get a callback.
local queued = false
soon = function()
	if queued then return end
	queued = true
	tern.timer(0, function(cx)
		queued = false
		if not cx then return end
		local ok, err = pcall(follow, cx)
		if not ok then warn("follow", err) end
		tern.timer(0, function(drawCx)
			if not drawCx then return end
			local drawn, drawErr = pcall(draw, drawCx)
			if not drawn then warn("draw", drawErr) end
		end)
	end)
end

local function go(cx, pane)
	local info = cx.session:pane(pane)
	if not info then return end
	if info.tab then
		for _, tab in cx.session:tabs() do
			if tab.id == info.tab then
				local current = cx.sessions:current()
				if tab.session and (not current or current.id ~= tab.session) then cx.sessions:switch(tab.session) end
				break
			end
		end
	end
	cx.layout:focus(pane)
end

local function shellQuote(text)
	return "'" .. string.gsub(text, "'", "'\\''") .. "'"
end

-- Opens a closed session again in a new tab of the current session. Its row
-- moves up to the open groups once the pane shows its title.
local function resume(cx, id)
	for _, entry in history do
		if entry.id == id then
			local cwd = if entry.cwd and tern.fs.exists(entry.cwd) then entry.cwd else nil
			local pane = cx.layout:new_tab({ cwd = cwd, command = "omp --resume " .. shellQuote(entry.path) })
			if not pane then cx:toast("error", "Couldn't reopen the session", entry.title) end
			return
		end
	end
end

local function toggle(cx)
	local pane = slot(cx)
	local tab = shownTab(cx)
	if pane and cx.session:tab_of(pane) == tab then
		setWant(false)
		cx.layout:close(pane)
		slotPane, panelTab, renderedPane, renderedSig = nil, nil, nil, nil
		return
	end
	setWant(true)
	if pane then
		if tab then pin(cx, tab) end
	else
		openPanel(cx, tab)
	end
end

tern.command({
	id = "toggle",
	title = "Show or hide omp Sessions",
	icon = "sparkle",
	keys = { "cmd+alt+shift+o" },
	run = function(cx)
		local ok, err = pcall(toggle, cx)
		if not ok then
			warn("toggle", err)
			cx:toast("error", "omp Sessions", tostring(err))
		end
	end,
})

-- ⌥⇧⌘L: saves the omp session in the focused pane for later, or brings it back.
local function toggleLaterFocused(cx)
	local pane = cx.session:focused()
	local info = pane and cx.session:pane(pane)
	local isAgent = false
	for _, agent in cx.agents:list() do
		if agent.pane == pane and agent.state ~= "exited" then isAgent = true end
	end
	if not info or not isAgent then
		cx:toast("info", "No omp session here", "Focus an omp session's pane first.")
		return
	end
	local id = idsByTitle()[oneLine(info.title, 200) or ""]
	if not id then
		cx:toast("info", "Not saved yet", "omp names a session after its first reply; try again then.")
		return
	end
	local on = later[id] == nil
	setLater(id, on)
	cx:toast("success", if on then "Saved for later" else "Back to active", oneLine(info.title, 80))
	draw(cx)
end

tern.command({
	id = "later",
	title = "Save this omp session for later (or bring it back)",
	icon = "sparkle",
	keys = { "cmd+alt+shift+l" },
	run = function(cx)
		local ok, err = pcall(toggleLaterFocused, cx)
		if not ok then
			warn("later", err)
			cx:toast("error", "omp Sessions", tostring(err))
		end
	end,
})

-- Move to closed: ends the omp session in `pane` between turns. Its row moves
-- to Closed once the pane is gone, and out of Later if it was there.
local function closeSession(cx, pane)
	for _, agent in cx.agents:list() do
		if agent.pane == pane then
			-- The menu was built before a new turn may have started.
			if agent.state == "working" or agent.state == "waiting_input" then
				cx:toast("info", "Session is busy", "Wait for its turn to end, then close it.")
				return
			end
			local info = cx.session:pane(pane)
			local id = info and idsByTitle()[oneLine(info.title, 200) or ""]
			if id and later[id] then setLater(id, false) end
			cx.agents:stop(pane)
			return
		end
	end
end

tern.on("canvas_action", function(ev, cx)
	if ev.act == "go" then
		local pane = tonumber(ev.value)
		if pane then
			local ok, err = pcall(go, cx, pane)
			if not ok then warn("go", err) end
		end
		return true
	end
	if ev.act == "resume" and ev.value then
		local ok, err = pcall(resume, cx, ev.value)
		if not ok then warn("resume", err) end
		return true
	end
	if ev.act == "close" then
		local pane = tonumber(ev.value)
		if pane then
			local ok, err = pcall(closeSession, cx, pane)
			if not ok then warn("close", err) end
			-- Same as Later: a timer may not run until the window renders again.
			local drawn, drawErr = pcall(draw, cx)
			if not drawn then warn("draw", drawErr) end
		end
		return true
	end
	if (ev.act == "later" or ev.act == "unlater") and ev.value then
		setLater(ev.value, ev.act == "later")
		-- Draw here, not from soon(): window timers run only after the window
		-- renders, and a quiet window may not render again until something else changes.
		local ok, err = pcall(draw, cx)
		if not ok then warn("draw", err) end
		return true
	end
	return false
end)

tern.on("window_start", function(_cx) soon() end)
for _, name in { "tab_created", "tab_closed", "pane_created", "pane_closed", "session_ended", "cwd" } do
	tern.on(name, function(_ev, _cx) soon() end)
end
-- omp can name or rename a session before or after it goes idle. Refresh
-- missing IDs at either point, without scanning for every working spinner.
local function refreshTitle(title)
	local name = oneLine(title, 200)
	if not name or name == "omp" then return end
	for _, entry in history do
		if entry.title == name then return end
	end
	scan()
end

tern.on("title", function(ev, cx)
	for _, agent in cx.agents:list() do
		if agent.pane == ev.pane and agent.state == "idle" then
			refreshTitle(ev.title)
			break
		end
	end
	soon()
end)

-- Pressing a row focuses the panel first. Redrawing then would replace the
-- row between press and release and swallow the click; nothing changes when
-- the panel itself takes focus, so skip it.
tern.on("focus", function(ev, _cx)
	if ev.pane ~= nil and ev.pane == slotPane then return end
	soon()
end)

tern.on("agent_state", function(ev, cx)
	local key = paneKey(ev.pane)
	-- An agent coming or going may be a session the history doesn't list yet.
	if ev.old == nil or ev.new == "exited" then
		scan()
	elseif ev.new == "idle" then
		local info = cx.session:pane(ev.pane)
		if info then refreshTitle(info.title) end
	end
	if ev.new == "exited" then
		marks[key] = nil
	else
		-- A new turn clears the last one's result; going idle keeps it (agent_finished may come first).
		local busy = ev.new == "working" or ev.new == "waiting_input"
		local old = marks[key]
		marks[key] = { since = os.time(), result = if busy or not old then nil else old.result }
	end
	saveMarks()
	soon()
end)

tern.on("agent_finished", function(ev, _cx)
	local key = paneKey(ev.pane)
	if ev.result == "done" or ev.result == "failed" then
		local mark = marks[key] or { since = os.time() }
		mark.result = ev.result
		marks[key] = mark
	else
		marks[key] = nil
		scan()
	end
	saveMarks()
	soon()
end)

-- Idle times only change when redrawn; redraw while the panel is wanted, and
-- read the session history again now and then for titles omp has changed.
local function tick(cx)
	tern.timer(IDLE_REFRESH_MS, tick)
	if not cx or not wantPanel then return end
	if tern.now() - lastScan >= HISTORY_REFRESH_MS then scan() end
	soon()
end
tern.timer(IDLE_REFRESH_MS, tick)
-- A reload keeps the canvas but not this VM's state: read the history, adopt
-- the panel and redraw it now.
scan()
soon()
