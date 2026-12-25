-- Drives search.luau the way Tern does and reads back what it drew.
local nodes, children, sent, focused = {}, { [""] = {} }, nil, nil
local ui = {
	el = function(key, parent)
		assert(not nodes[key] and children[parent], "bad node " .. key)
		nodes[key], children[key] = { parent = parent, text = "", class = "" }, {}
		table.insert(children[parent], key)
	end,
	text = function(key, value) nodes[key].text = value end,
	classes = function(key, value) nodes[key].class = value end,
	attr = function(key) assert(nodes[key]) end,
	bind = function(key) assert(nodes[key]) end,
	shortcut = function(key) assert(nodes[key]) end,
	scroll_into_view = function(key) assert(nodes[key]) end,
	layer = function(key, _, opts) assert(nodes[key]) focused = opts.focus end,
	send = function(_, name, value) sent = name .. " " .. value end,
}
function ui.remove(key)
	for _, child in table.clone(children[key]) do ui.remove(child) end
	local siblings = children[nodes[key].parent]
	table.remove(siblings, table.find(siblings, key))
	nodes[key], children[key] = nil, nil
end

local function check(condition, label)
	assert(condition, label)
	report("PASS " .. label)
end
local function text(key, class)
	local parts = {}
	for _, child in children[key] do
		if not class or nodes[child].class == class then table.insert(parts, nodes[child].text) end
	end
	return table.concat(parts, "|")
end
local function titles()
	local found = {}
	for _, key in children.list do
		table.insert(found, if nodes[key .. "/title"] then (text(key .. "/title"):gsub("|", "")) else nodes[key].text)
	end
	return table.concat(found, "\n")
end
local function type(query) program.event(ui, { ev = "input", key = "field", value = query }) end
local function press(action) program.event(ui, { ev = "shortcut", key = "field", value = action }) end

local items = {}
for _, title in {
	"FILE: Add file from another location", "Compare orcas", "MATCH: Fix opportunities", "Tidy the orcabot",
	"Meeting notes", "🐳 ORCA: Check Orca setup",
} do
	table.insert(items, { title = title, folder = "demo", detail = "closed · 1d ago" })
end
items[5].folder = "orca"
program.mount(ui, { items = items })
check(focused == "field" and #children.list == #items, "Search opens focused with every session")

type("orca")
check(titles() == "🐳 ORCA: Check Orca setup\nCompare orcas\nTidy the orcabot\nMeeting notes",
	"Whole word, then word start, then folder only; scattered letters never match")
check(text("row1/title", "hit") == "ORCA", "The matched word is highlighted")
press("open")
check(sent == "open 6", "Enter opens the best match")
press("down")
press("open")
check(sent == "open 2", "Arrow keys move the selection")
press("up")
press("up")
press("open")
check(sent == "open 6", "The selection stops at the first row")

type("  setup   ORCA ")
check(titles() == "🐳 ORCA: Check Orca setup", "Every word must match, in any order and case")
type("demo orca")
check(titles():find("^🐳 ORCA") and not titles():find("Meeting"), "Words can match the title and the folder")
type("[%a")
check(titles() == "No sessions match", "Pattern characters are plain text")
sent = nil
press("down")
press("open")
check(not sent, "Nothing opens without a match")
type("")
check(#children.list == #items, "Clearing the query restores the list")
program.event(ui, { ev = "click", key = "row3", target = "row3/title" })
check(sent == "open 3", "Clicking a row opens it")
sent = nil
program.event(ui, { ev = "click", key = "scrim", target = "field" })
check(not sent, "Clicking inside the window keeps it open")
program.event(ui, { ev = "click", key = "scrim", target = "scrim" })
check(sent == "close ", "Clicking outside closes it")

ui.remove("scrim")
local many = {}
for i = 1, 60 do many[i] = { title = "Session " .. i, detail = "idle" } end
program.mount(ui, { items = many })
check(#children.list == 51 and titles():find("10 more"), "Long lists are capped with a count")
type("session 60")
check(titles() == "Session 60", "Sessions past the cap can still be found")
