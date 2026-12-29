finishScan(disk)
local function check(condition, label)
	assert(condition, label)
	report("PASS " .. label)
end
local function move()
	toastTitle = nil
	events.canvas_action({ act = "close", value = "11:a" }, cx)
	finishScan(disk)
end
local data = model(cx)
check(#data.open == 1 and data.open[1].id == "a" and data.closed[1].id == "b", "Same title and folder, different IDs; foreign chat excluded")
commands.later(cx)
check(later.a and not later.b, "Shortcut saves exact live ID")
focused = 12
commands.later(cx)
check(later.a and not later.b, "Foreign chat cannot modify Later")
second.cwd = "/gone"
resume(cx, "b")
check(not launch, "Missing project cannot resume elsewhere")
second.cwd = "/team's demo"
resume(cx, "b")
check(launch.cwd == second.cwd and launch.command:find("team'\\''s demo", 1, true), "Quoted project directory survives resume")

launch = nil
local old = { id = "old", title = "Shared", path = "/old.jsonl", cwd = "/demo", mtime = 1 }
local catalog = { history = { first, old }, panes = disk.panes }
local function openSearch()
	commands.search(cx)
	finishScan(catalog)
	return mounted.model.items
end
local function choose(index)
	mounted.event({ ev = "open", value = tostring(index) }, cx)
end
local onlyOmp = isOmp
isOmp = function() return true end
other.title = "Newer"
marks["11"], marks["12"] = { since = 10 }, { since = 20 }
local ordered = openSearch()
check(ordered[1].title == "Newer" and ordered[2].title == "Shared", "Search lists the most recently active open session first")
isOmp, other.title = onlyOmp, "Shared"
marks["11"], marks["12"] = nil, nil
local listed = openSearch()
check(#listed == 2 and listed[1].title == listed[2].title and listed[1].folder == "demo", "Search includes folders and hides duplicate live files")
mounted.event({ ev = "close", value = "" }, cx)
check(not mounted and not launch and focused == 12 and later.a, "Cancelling search leaves focus and Later unchanged")
openSearch()
choose(1)
check(not mounted and focused == 11 and not launch and later.a, "An open search result jumps to its pane")
openSearch()
choose(2)
check(launch.command:find("/old.jsonl", 1, true) and not byId.old, "Same-label historical result opens the exact file outside sidebar history")
launch = nil
old.path = "/missing.jsonl"
openSearch()
choose(2)
check(not launch and toastTitle == "Session file unavailable", "Missing search result cannot reopen a different session")
finishScan(disk)

for _, state in { "working", "waiting_input" } do
	target.state = state
	move()
	check(not closedPane and later.a, "Stale close refused during " .. state)
end
target.state = "idle"
locked = true
move()
check(not closedPane and later.a, "Lock prevents close")
locked = false
local currentPath = editorPath
for _, path in { currentPath, "dock/composer/0/line/input" } do
	editorPath = path
	draft = "unsent"
	move()
	check(not closedPane and later.a and toastTitle == "Unsent draft", "Draft stays open: " .. path)
	draft = ""
	closeMode = "dialog"
	focused = 12
	move()
	check(focused == 11 and pendingClose and later.a, "Empty prompt reaches native confirmation: " .. path)
	overrides.close_pane()
	closeMode = nil
end
editorPath = "dock/unknown"
move()
check(not closedPane and later.a and toastTitle == "Couldn't read the prompt", "Unknown editor keeps Later session open")
editorPath = currentPath
draft = nil
move()
check(not closedPane and later.a and toastTitle == "Couldn't read the prompt", "Missing editor text prevents close")
draft = ""
closeMode = "error"
move()
check(not closedPane and later.a, "Failed native close preserves Later")
closeMode = "dialog"
move()
check(not closedPane and later.a, "Pending confirmation preserves Later")
overrides.close_pane()
agents = { other }
events.pane_closed({ pane = 11 }, cx)
check(later.a, "Cancelled close cannot unmark the next normal close")
agents = { target, other }

move()
agents = { other }
events.agent_finished({ pane = 11, result = "exited" }, cx)
events.pane_closed({ pane = 11 }, cx)
check(later.a and not moved.a, "Independent /exit after dismissal preserves Later")
agents = { target, other }
finishScan(disk)

disk.panes["11"] = nil
move()
check(not closedPane and later.a, "No move when the live file disappears")
local function canClose(row)
	for _, item in agentRow(row, os.time(), true).p.actions.menu do
		if type(item) == "table" and item.label == "Move to closed" then return true end
	end
	return false
end
check(not canClose(model(cx).open[1]), "Named but unsaved session cannot be archived")
target.title = "omp"
check(model(cx).open[1].fresh and not canClose(model(cx).open[1]), "Empty pane stays New without a destructive menu item")
target.title = "Renamed"
events.title({ pane = 11, title = target.title }, cx)
finishScan(disk)
first.title = target.title
disk.panes["11"] = "a"
timers[600](cx)
finishScan(disk)
check(model(cx).open[1].id == "a" and canClose(model(cx).open[1]), "Late disk write is picked up without switching tabs")
closeMode = "dialog"
move()
agents = { other }
events.agent_finished({ pane = 11, result = "closed" }, cx)
events.pane_closed({ pane = 11 }, cx)
check(not later.a and model(cx).closed[1].id == "a", "Confirmed move puts even an old session in Closed")
finishScan(disk)

agents = { target }
wantPanel = true
installHistory(disk)
model(cx)
agents = {}
queued = false
timers[1000](cx)
check(queued and #scans == 1 and model(cx).closed[1].id == "a", "Silent daemon close refreshes rows and schedules layout recovery")

local function closedList(hidden)
	return groupView("closed", "Closed", { first, second }, os.time(), false, hidden).c
end
local function pressHeader(button)
	local act, value = button.p.actions.click:match("^(%w+)=(%w+)$")
	events.canvas_action({ act = act, value = value }, cx)
end
focused = 11
pressHeader(closedList(0)[1])
focused = 12
local collapsed = closedList(3)
check(#collapsed == 1 and collapsed[1].p.text:match("5$") and store.folded.closed, "Another tab sees Closed folded with its full count")
local idle = groupView("idle", "Idle", { { pane = 12, title = "Other", state = "idle" } }, os.time(), false, 0)
check(idle.c[2].p.name == "Other", "Folding Closed leaves Idle expanded")
pressHeader(collapsed[1])
focused = 11
local reopened = closedList(0)
check(reopened[2].p.key == first.id and reopened[3].p.key == second.id and not store.folded.closed, "Expanding from the second tab restores the first tab's rows")

-- Which section shows the live session, and what its Later menu item says.
local function place()
	local current = model(cx)
	local where
	for _, section in render(current, os.time()).c do
		for _, row in section.c do
			if row.kind == "agent" and row.p.key == "11" then where = section.p.key end
		end
	end
	return where, laterItem(current.open[1]).label
end
agents = { target }
disk.panes["11"] = "a"
installHistory(disk)
setLater("a", true)
for _, step in {
	{ "idle", "later", "Back to active" },
	{ "working", "working", "Don't return to Later" },
	{ "waiting_input", "waiting", "Don't return to Later" },
	{ "idle", "later", "Back to active" },
} do
	target.state = step[1]
	local where, label = place()
	check(where == step[2] and label == step[3] and later.a, "Later session while " .. step[1] .. " shows under " .. step[2])
end
target.state = "working"
events.canvas_action({ act = "unlater", value = "a" }, cx)
local where, label = place()
check(where == "working" and label == "Save for later when done", "Unmarking a running session keeps it in Working")
target.state = "idle"
check(place() == "idle", "An unmarked session finishes in Idle")

-- Panel width. Tab 1 is [omp 11]; tab 2 is [omp 21 | browser 22]; 99 is the panel.
local function leaf(pane) return { pane = pane } end
local function right(id, ratio, a, b) return { id = id, split = "right", ratio = ratio, a, b } end
local trees = { right(1, 0.22, leaf(99), leaf(11)), right(2, 0.5, leaf(21), leaf(22)) }
local panelIn = 1
cx.session.layout = function(_, tab) return trees[tab] and { root = trees[tab] } end
cx.session.pane = function(_, pane) return { pane = pane } end
cx.session.tab_of = function(_, pane) return if pane == 99 then panelIn else nil end
cx.layout.set_ratio = function(_, tab, id, ratio)
	local function visit(node)
		if node.id == id then node.ratio = ratio end
		if node.split then visit(node[1]) visit(node[2]) end
	end
	visit(trees[tab])
	return true
end
cx.layout.move = function()
	trees = { leaf(11), right(2, 0.5, right(3, 0.5, leaf(99), leaf(21)), leaf(22)) }
	panelIn = 2
	return true
end
local function near(a, b) return math.abs(a - b) < 0.001 end
slotPane, share, sizedShape = 99, 0.22, nil
pin(cx, 2)
check(near(trees[2][1].ratio * 0.5, 0.22), "The panel keeps its width in a tab split with a browser")
trees[2] = right(3, 0.44, leaf(99), leaf(21))
pin(cx, 2)
check(near(trees[2].ratio, 0.22) and near(share, 0.22), "Closing the browser doesn't widen the panel or its saved width")
trees[2].ratio = 0.3
pin(cx, 2)
check(near(trees[2].ratio, 0.3), "A divider mid-drag isn't pulled back")
events.split_resized({ tab = 2, split = 3, ratio = 0.3 }, cx)
check(near(share, 0.3) and near(store["panel-share"], 0.3), "Dragging the panel's edge saves its width")
trees[2] = right(3, 0.6, leaf(99), right(4, 0.7, leaf(21), leaf(22)))
events.split_resized({ tab = 2, split = 4, ratio = 0.7 }, cx)
check(near(share, 0.3), "Dragging another divider leaves the saved width alone")
