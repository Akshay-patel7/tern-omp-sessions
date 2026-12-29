--!nonstrict
-- omp Sessions: one panel listing every running omp session in this window,
-- grouped by what each needs from you. Click a row to go to that session.
--
-- Tern panes belong to one tab, so the panel follows you: whenever another tab
-- is shown it moves there, full height on the left. The follow approach is
-- adapted from Overseer (github.com/mmnavarr/overseer, MIT).
--
-- Tern gives each window callback 50 ms, cx calls included, and pauses a hook
-- that runs over. Keep drawing separate from layout changes.

local ui = tern.ui

local TITLE = "omp Sessions"
local ABOUT = "Every running omp session in this window, grouped by state. Click a row to go to it."
local OWNER = tern.plugin.id
local DEFAULT_SHARE = 0.22
local IDLE_REFRESH_MS = 30000

-- The panel's share of the tab's width: what you last dragged it to, in any tab.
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

-- The split whose divider sets the pane's width while it sits on the left edge,
-- and the share of the tab that split spans; nil elsewhere. In a tab that was
-- already split, the panel shares the left column: [[panel | omp] | browser].
local function widthSplit(root, pane)
	local node, split, span = root, nil, 1
	while node and not node.pane do
		if node.split == "right" then
			if not hasPane(node[1], pane) then return nil end
			if split then span *= split.ratio end
			split, node = node, node[1]
		else
			node = if hasPane(node[1], pane) then node[1] else node[2]
		end
	end
	if node and node.pane == pane then return split, span end
	return nil
end

local function shapeOf(node)
	if not node then return "" end
	if node.pane then return tostring(node.pane) end
	return node.split .. "(" .. shapeOf(node[1]) .. "," .. shapeOf(node[2]) .. ")"
end

-- Gives the panel its share of the tab. Closing a pane collapses its split and
-- can leave the panel far wider, so this runs again whenever the tab's panes
-- change, and only then: a divider being dragged must not be pulled back.
local sizedShape = nil
local function keepWidth(cx, tab, pane)
	local layout = cx.session:layout(tab)
	if not layout then return end
	local shape = tab .. ":" .. shapeOf(layout.root)
	if shape == sizedShape then return end
	sizedShape = shape
	local split, span = widthSplit(layout.root, pane)
	if not split then return end
	local ratio = math.min(share / span, 0.9)
	if math.abs(split.ratio - ratio) > 0.005 then cx.layout:set_ratio(tab, split.id, ratio) end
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

-- Only Closed is age/size limited. Read open and saved sessions independently.
local HISTORY_DAYS = 7
local HISTORY_SHOWN = 40
local HISTORY_REFRESH_MS = 60000
local history, byId, paneIds = {}, {}, {}
local scanning, scanPending, lastScan = false, false, -math.huge
-- Keep an explicit move visible for a week even when the file itself is older.
local moved = tern.kv.get("moved")
if type(moved) ~= "table" then moved = {} end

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

local soon -- defined below; a finished scan redraws

local function isOmp(cx, agent)
	if agent.state == "exited" or agent.kind ~= "agent" then return false end
	-- A shell running omp still has program = "zsh". Other chat blocks can
	-- report the same states as omp but don't own an omp surface.
	local surface = cx.session:surface(agent.pane, { nodes = 1 })
	local role = surface and surface.surface and str(surface.surface.role)
	return role ~= nil and string.sub(role, 1, 4) == "omp."
end

local function liveAgent(cx, pane)
	for _, agent in cx.agents:list() do
		if agent.pane == pane and isOmp(cx, agent) then return agent end
	end
	return nil
end

local function installHistory(stdout)
	local result = tern.json.decode(stdout)
	local index = {}
	for _, entry in result.history do
		entry.title = oneLine(entry.title, 200)
		entry.cwd = str(entry.cwd)
		index[entry.id] = entry
	end
	history, byId, paneIds = result.history, index, result.panes
end

local function readSessions(home, range, keep, callback)
	local argv = { "/usr/bin/perl", "sessions.pl", home .. "/.omp/agent/sessions", range }
	local opts = { timeout_ms = 10000, stdin = tern.json.encode(keep) }
	return pcall(tern.process.run, argv, opts, callback)
end

-- A title event can arrive before omp creates or rewrites the header. Coalesce
-- events, then retry only the affected pane, never guess an ID from its title.
local expected, afterScan, retryTimer = {}, nil, nil
-- Panes that began a turn, with the Later marks at that moment, until a scan
-- confirms their session: /new and /resume can leave the cached id out of date.
local turns = {}
local function scan()
	if scanning then
		scanPending = true
		return
	end
	local home = tern.getenv("HOME")
	if not home then return end
	local cutoff = os.time() - HISTORY_DAYS * 86400
	local keep = { version = 1 } -- force a JSON object even with no saved ids
	for id in later do keep[id] = true end
	local pruned = false
	for id, when in moved do
		if when >= cutoff then keep[id] = true else moved[id], pruned = nil, true end
	end
	if pruned then tern.kv.set("moved", moved) end
	scanning, lastScan = true, tern.now()
	local ok, err = readSessions(home, tostring(cutoff), keep, function(result, cx)
		scanning = false
		local parsed, problem
		if result.status == 0 then
			parsed, problem = pcall(installHistory, result.stdout)
			if not parsed then warn("parse sessions", problem) end
		else
			warn("scan sessions", result.stderr)
		end
		if parsed and not scanPending then
			-- Running a session brings it back from Later. A mark made since the
			-- turn began ("Save for later when done") stays.
			for key, marked in turns do
				local id = paneIds[key]
				if id and later[id] and later[id] == marked[id] then setLater(id, false) end
			end
			turns = {}
		end
		if scanPending then
			scanPending = false
			scan()
		elseif cx then
			local action = afterScan
			afterScan = nil
			if action then
				if parsed then action(cx) else cx:toast("error", "Couldn't verify the session", "Please try again.") end
			end
			local retry = false
			for key, request in expected do
				local entry = byId[paneIds[key]]
				if (entry and entry.title == request.title) or request.left == 0 then
					expected[key] = nil
				else
					request.left -= 1
					retry = true
				end
			end
			if retry and not retryTimer then
				retryTimer = tern.timer(600, function()
					retryTimer = nil
					if next(expected) then scan() end
				end)
			end
		end
		soon()
	end)
	if not ok then
		scanning, afterScan = false, nil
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

-- External `tern close` can remove a pane without a pane_closed or
-- agent_finished event. Check only while the sidebar has live rows. A missing
-- pane needs a layout pass too: it may have left the panel alone in its tab.
local visibleAgents, watching
local function checkPanes(cx)
	watching = false
	if not cx or not wantPanel or not next(visibleAgents) then return end
	for key in visibleAgents do
		if not cx.session:pane(tonumber(key)) then
			paneIds[key], expected[key] = nil, nil
			soon()
			scan()
			return
		end
	end
	watching = true
	tern.timer(1000, checkPanes)
end

local function openRows(cx, ids, titleLimit)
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
	local openIds = {}
	for _, agent in cx.agents:list() do
		if isOmp(cx, agent) then
			local key = paneKey(agent.pane)
			local mark = marks[key]
			live[key] = true
			local info = cx.session:pane(agent.pane)
			local cwd = str(agent.cwd) or (info and str(info.cwd)) or ""
			local id = ids[key]
			if id then openIds[id] = true end
			local title = info and oneLine(info.title, titleLimit)
			local untitled = not title or title == "omp"
			if untitled then title = basename(cwd) or "omp" end
			local said = oneLine(agent.last_message, 240)
			local tab = info and info.tab and tabs[info.tab]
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
	visibleAgents = live
	if not watching and next(live) then
		watching = true
		tern.timer(1000, checkPanes)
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
	return rows, openIds
end

local function model(cx)
	local rows, openIds = openRows(cx, paneIds, 80)
	local closed, laterClosed = {}, {}
	local oldest = os.time() - HISTORY_DAYS * 86400
	for _, entry in history do
		if not openIds[entry.id] then
			local row = {
				id = entry.id, title = entry.title, folder = basename(entry.cwd),
				mtime = math.max(entry.mtime, moved[entry.id] or 0),
				later = later[entry.id],
			}
			if row.later then
				table.insert(laterClosed, row)
			elseif row.mtime >= oldest then
				table.insert(closed, row)
			end
		end
	end
	if next(moved) then
		table.sort(closed, function(a, b)
			if a.mtime == b.mtime then return a.id < b.id end
			return a.mtime > b.mtime
		end)
	end
	local hidden = math.max(#closed - HISTORY_SHOWN, 0)
	for i = #closed, HISTORY_SHOWN + 1, -1 do closed[i] = nil end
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

-- A session marked during its turn moves to Later when the turn ends.
local function isBusy(row)
	return row.state == "working" or row.state == "waiting_input"
end

local function inLater(row)
	return row.later and not isBusy(row)
end

local function with(node, props)
	local p = node.p or {}
	for k, v in props do p[k] = v end
	node.p = p
	return node
end

-- The row menu's Later toggle.
local function laterItem(row)
	local busy = isBusy(row)
	if row.later then
		return { id = "unlater=" .. row.id, label = if busy then "Don't save for later" else "Back to active" }
	end
	return { id = "later=" .. row.id, label = if busy then "Save for later when done" else "Save for later" }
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
	-- A pane without a verified history file has no way back.
	if row.id and row.state == "idle" then
		table.insert(menu, {
			id = "close=" .. paneKey(row.pane) .. ":" .. row.id,
			label = "Move to closed",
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

-- Tern's built-in canvas folds are local and don't emit canvas_action.
-- Own the disclosure buttons so each category has one state across tabs.
local folded = tern.kv.get("folded")
if type(folded) ~= "table" then folded = {} end

local function groupView(key, label, rows, now, showFolder, hidden)
	local collapsed = folded[key] == true
	local action = (if collapsed then "Expand " else "Collapse ") .. label
	local children = {
		ui.button(label .. "  " .. (#rows + hidden), {
			key = "head", role = "omp-sessions.disclosure", variant = "quiet", size = "sm",
			icon = if collapsed then "chev-r" else "chev",
			title = action, aria = action,
			actions = { click = "fold=" .. key },
		}),
	}
	if not collapsed then
		for _, row in rows do
			local renderRow = if row.pane then agentRow else closedRow
			table.insert(children, renderRow(row, now, showFolder))
		end
		if hidden > 0 then table.insert(children, ui.overflow(hidden)) end
	end
	return ui.node("col", { key = key, gap = "none" }, children)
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
		if inLater(row) then saved += 1 end
		if row.fresh then fresh += 1 else live += 1 end
	end
	local summary = if live == 1 then "1 open" else live .. " open"
	if fresh > 0 then summary ..= " · " .. fresh .. " new" end
	if saved > 0 then summary ..= " · " .. saved .. " for later" end
	local sub = if shared then shared .. " · " .. summary else summary
	return ui.node("col", { key = "header", role = "omp-sessions.header", gap = "none" }, {
		ui.node("row", { justify = "between" }, {
			with(ui.text({ ui.span("Sessions") }), { role = "omp-sessions.title" }),
			ui.button("", {
				key = "search", role = "omp-sessions.search", variant = "quiet", size = "sm",
				icon = "search", title = "Search sessions (⌥⇧⌘K)", aria = "Search sessions",
				actions = { click = "search" },
			}),
		}),
		with(ui.text({ ui.span(sub) }), { role = "omp-sessions.subtitle" }),
	})
end

local function render(data, now)
	local buckets = { waiting = {}, working = {}, idle = {}, new = {} }
	local saved = {}
	for _, row in data.open do
		if inLater(row) then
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
			table.insert(sections, groupView(group.key, group.head, list, now, showFolder, 0))
		end
	end
	-- Later: what you set aside, open or closed, most recently saved first.
	if #saved > 0 then
		table.sort(saved, function(a, b)
			if a.later == b.later then return a.title < b.title end
			return a.later > b.later
		end)
		table.insert(sections, groupView("later", "Later", saved, now, showFolder, 0))
	end
	if #data.closed > 0 then
		table.insert(sections, groupView("closed", "Closed", data.closed, now, showFolder, data.hidden))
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
	if from ~= tab or firstLeaf(layout.root) ~= pane then
		local target = firstLeaf(layout.root, pane)
		if not target or not cx.layout:move(pane, target, "left", { focus = false }) then return end
	end
	keepWidth(cx, tab, pane)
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
	if tab then keepWidth(cx, tab, pane) end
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

-- Reconcile the layout and draw in separate callbacks.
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
				-- Size the split before focus so Tern doesn't slide it into a full-width thread.
				if slotPane and panelTab ~= tab.id and not ownTab(cx, tab.id) then pin(cx, tab.id) end
				break
			end
		end
	end
	cx.layout:focus(pane)
end

local function shellQuote(text)
	return "'" .. string.gsub(text, "'", "'\\''") .. "'"
end

local function available(cx, entry)
	if not entry or not tern.fs.exists(entry.path) then
		cx:toast("error", "Session file unavailable", "Refresh the sidebar and try again.")
		scan()
		return false
	end
	if not entry.cwd or entry.cwd:sub(1, 1) ~= "/" or not tern.fs.exists(entry.cwd .. "/.") then
		cx:toast("error", "Project folder unavailable", entry.cwd or "This session has no saved project folder.")
		return false
	end
	return true
end

local function resume(cx, id, searchEntry)
	for key, current in paneIds do
		if current == id and liveAgent(cx, tonumber(key)) then
			go(cx, tonumber(key))
			return
		end
	end
	local entry = searchEntry or byId[id]
	if not available(cx, entry) then return end
	-- Tern silently falls back to another cwd if the directory vanishes at spawn.
	local command = "cd -- " .. shellQuote(entry.cwd) .. " && exec omp --resume " .. shellQuote(entry.path)
	local pane = cx.layout:new_tab({ cwd = entry.cwd, command = command })
	if not pane then cx:toast("error", "Couldn't reopen the session", entry.title) end
end

-- search.luau draws and ranks the list. It answers with an item's index, so a
-- title is never used as an identity.
local function pickSession(cx, result)
	local rows, openIds = openRows(cx, result.panes, math.huge)
	local items, targets = {}, {}
	local function offer(item, target)
		table.insert(items, item)
		table.insert(targets, target)
	end
	table.sort(rows, function(a, b) return (a.since or 0) > (b.since or 0) end)
	local now = os.time()
	for _, row in rows do
		local detail = groupOf(row)
		if detail == "waiting" then detail = "needs you" end
		if inLater(row) then detail = "Later · " .. detail end
		if row.since then detail ..= " · " .. ago(now - row.since) end
		offer({
			title = if row.fresh then "New session" else row.title, folder = row.folder, detail = detail,
		}, { pane = row.pane, id = row.id })
	end
	for _, entry in result.history do
		if not openIds[entry.id] then
			local age = ago(now - math.max(entry.mtime, moved[entry.id] or 0))
			offer({
				title = entry.title, folder = basename(entry.cwd),
				detail = (if later[entry.id] then "Later · closed · " else "closed · ") .. age,
			}, { entry = entry })
		end
	end
	if #items == 0 then
		cx:toast("info", "No omp sessions found")
		return
	end
	tern.ui.mount("search", {
		ui = "search",
		slot = "overlay.modal",
		model = { items = items },
		event = function(ev, current)
			tern.ui.unmount("search")
			local target = ev.ev == "open" and targets[tonumber(ev.value)]
			if not target then return end
			if target.entry then
				resume(current, target.entry.id, target.entry)
				return
			end
			local id = paneIds[paneKey(target.pane)]
			if (id and target.id and id ~= target.id) or not liveAgent(current, target.pane) then
				current:toast("info", "Session changed", "Search again to find the session.")
				return
			end
			go(current, target.pane)
		end,
		closed = function(reason, err)
			if reason == "failed" then warn("search window", err) end
		end,
	})
end

-- Search is a snapshot, independent of the sidebar's rolling history and close checks.
local searching = false
local function search(cx)
	if searching then return end
	local home = tern.getenv("HOME")
	if not home then
		cx:toast("error", "Couldn't locate omp sessions")
		return
	end
	searching = true
	local ok, err = readSessions(home, "--all", { version = 1 }, function(result, current)
		searching = false
		if not current then return end
		local decoded, data
		if result.status == 0 then decoded, data = pcall(tern.json.decode, result.stdout) end
		if decoded then
			pickSession(current, data)
		else
			warn("search sessions", data or result.stderr)
			current:toast("error", "Couldn't search sessions", "Try again.")
		end
	end)
	if not ok then
		searching = false
		warn("search sessions", err)
		cx:toast("error", "Couldn't search sessions", "Try again.")
	end
end

tern.command({
	id = "search",
	title = "Search omp sessions",
	icon = "search",
	keys = { "cmd+alt+shift+k" },
	run = search,
})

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
	if not info or not liveAgent(cx, pane) then
		cx:toast("info", "No omp session here", "Focus an omp session's pane first.")
		return
	end
	local id = paneIds[paneKey(pane)]
	if not id then
		scan()
		cx:toast("info", "Not saved yet", "Wait for omp to save this session, then try again.")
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

-- Native close can finish immediately or open Tern's confirmation dialog.
-- Do not change saved state until Tern actually removes the target pane.
local pendingClose
local function completeClose(cx, pane)
	local request = pendingClose
	if not request or request.pane ~= pane or cx.session:pane(pane) then return end
	pendingClose = nil
	local id = request.id
	moved[id] = os.time()
	tern.kv.set("moved", moved)
	if later[id] then setLater(id, false) end
end

local function closeSession(cx, pane, id)
	local agent = liveAgent(cx, pane)
	if not agent or paneIds[paneKey(pane)] ~= id then
		cx:toast("info", "Session changed", "Choose the session again.")
		return
	end
	if agent.state ~= "idle" then
		cx:toast("info", "Session is busy", "Wait for its turn to end, then close it.")
		return
	end
	if not available(cx, byId[id]) then return end
	for _, session in cx.session:sessions() do
		if session.id == agent.session and session.locked then
			cx:toast("info", "Session is locked", "Unlock it in Tern before closing this pane.")
			return
		end
	end
	-- Older omp sessions use a numbered composer child. Only fall back if the new node is absent.
	local surface = cx.session:surface(pane, { root = "dock/composer/composer/line/input", nodes = 1 })
		or cx.session:surface(pane, { root = "dock/composer/0/line/input", nodes = 1 })
	local input = surface and surface.main
	if not input or input.k ~= "editor" or not input.p or type(input.p.text) ~= "string" then
		cx:toast("info", "Couldn't read the prompt", "Open the session and check for a draft before closing it in Tern.")
		return
	end
	if input.p.text ~= "" then
		cx:toast("info", "Unsent draft", "Send or clear the prompt before moving this session to Closed.")
		return
	end
	go(cx, pane)
	if cx.session:focused() ~= pane then return end
	-- agents:stop and layout:close bypass both locks and Confirm before closing.
	cx:command("close_pane")
	pendingClose = { pane = pane, id = id }
	completeClose(cx, pane)
end

-- A new native close is not the result of a previous, cancelled sidebar close.
for _, command in { "close_pane", "close_tab" } do
	tern.override(command, function()
		pendingClose = nil
		return false
	end)
end

tern.on("canvas_action", function(ev, cx)
	pendingClose, afterScan = nil, nil
	if ev.act == "search" then
		search(cx)
		return true
	end
	if ev.act == "fold" and ev.value then
		folded[ev.value] = if folded[ev.value] then nil else true
		tern.kv.set("folded", folded)
		renderedSig = nil
		draw(cx)
		return true
	end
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
		local key, id = string.match(ev.value or "", "^(%d+):([%w%-]+)$")
		if key then
			-- Verify the pane still owns the file that the menu was built for.
			afterScan = function(current)
				local ok, err = pcall(closeSession, current, tonumber(key), id)
				if not ok then
					warn("close", err)
					current:toast("error", "Couldn't close the session", "Your Later mark hasn't changed.")
				end
			end
			scan()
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

-- Fires only for your own drag or resize command, never for a layout change.
tern.on("split_resized", function(ev, cx)
	local layout = slotPane and cx.session:layout(ev.tab)
	if not layout then return end
	local split, span = widthSplit(layout.root, slotPane)
	if not split or split.id ~= ev.split then return end
	share = math.clamp(span * split.ratio, 0.12, 0.5)
	tern.kv.set("panel-share", share)
end)

tern.on("window_start", function(_cx) soon() end)
for _, name in { "tab_created", "tab_closed", "pane_created", "session_ended", "cwd" } do
	tern.on(name, function(_ev, _cx) soon() end)
end

local function departed(pane)
	local key = paneKey(pane)
	paneIds[key], expected[key] = nil, nil
	soon()
end

tern.on("pane_closed", function(ev, cx)
	completeClose(cx, ev.pane)
	departed(ev.pane)
end)

local function refreshTitle(pane, title)
	local name = oneLine(title, 200)
	if not name or name == "omp" then return end
	local key = paneKey(pane)
	expected[key] = { title = name, left = 3 }
	scan()
end

tern.on("title", function(ev, cx)
	for _, agent in cx.agents:list() do
		if agent.pane == ev.pane and agent.state == "idle" and isOmp(cx, agent) then
			refreshTitle(ev.pane, ev.title)
			break
		end
	end
	soon()
end)

-- Pressing a row focuses the panel first. Redrawing then would replace the
-- row between press and release and swallow the click; nothing changes when
-- the panel itself takes focus, so skip it.
tern.on("focus", function(ev, cx)
	if pendingClose and ev.pane ~= pendingClose.pane and cx.session:pane(pendingClose.pane) then
		pendingClose = nil
	end
	if ev.pane and ev.pane == slotPane and lastFocused and cx.session:pane(lastFocused) then return end
	soon()
end)

tern.on("agent_state", function(ev, cx)
	local key = paneKey(ev.pane)
	-- An agent coming or going may be a session the history doesn't list yet.
	if ev.new == "exited" then
		departed(ev.pane)
		scan()
	elseif not liveAgent(cx, ev.pane) then
		return
	elseif ev.new == "idle" then
		local info = cx.session:pane(ev.pane)
		if info then refreshTitle(ev.pane, info.title) end
	elseif ev.old == nil then
		scan()
	end
	if pendingClose and pendingClose.pane == ev.pane then pendingClose = nil end
	if ev.new == "exited" then
		marks[key] = nil
	else
		-- A new turn clears the last one's result; going idle keeps it (agent_finished may come first).
		local busy = ev.new == "working" or ev.new == "waiting_input"
		if busy and ev.old == "idle" then
			turns[key] = table.clone(later)
			scan()
		end
		local old = marks[key]
		marks[key] = { since = os.time(), result = if busy or not old then nil else old.result }
	end
	saveMarks()
	soon()
end)

tern.on("agent_finished", function(ev, cx)
	local key = paneKey(ev.pane)
	if ev.result == "done" or ev.result == "failed" then
		local mark = marks[key] or { since = os.time() }
		mark.result = ev.result
		marks[key] = mark
	else
		-- /exit reports "exited"; accepting Tern's dialog reports "closed"
		-- immediately before pane_closed, which commits the move.
		if ev.result == "exited" and pendingClose and pendingClose.pane == ev.pane then
			pendingClose = nil
		end
		marks[key] = nil
		departed(ev.pane)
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
