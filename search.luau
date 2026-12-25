-- The search window. Tern's own picker (cx:pick) matches scattered letters and
-- keeps the order it was given, so "orca" would list "for ... chart" first.
-- The model is { items = { { title, folder, detail, current } } }, open
-- sessions first, then newest first. `open` answers with an item's index.
local SHOWN = 50

local items, order = {}, {}
local selected = 1

-- How well `word` matches `title`, and where: 4 for a whole word, 3 for the
-- start of one, 2 for the middle of one, 0 for no match.
local function rate(title, word)
	local best, from, to = 0, 0, 0
	local start, stop = string.find(title, word, 1, true)
	while start do
		local opens = not string.match(string.sub(title, start - 1, start - 1), "%w")
		local closes = not string.match(string.sub(title, stop + 1, stop + 1), "%w")
		local score = 2
		if opens then score = if closes then 4 else 3 end
		if score > best then best, from, to = score, start, stop end
		start, stop = string.find(title, word, start + 1, true)
	end
	return best, from, to
end

-- Every word must be in the title or the folder. A folder match scores 1, so
-- it never outranks the same word in a title.
local function match(item, words)
	local title, folder = string.lower(item.title), string.lower(item.folder or "")
	local total, hits = 0, {}
	for _, word in words do
		local score, from, to = rate(title, word)
		if score > 0 then
			table.insert(hits, { from = from, to = to })
		elseif string.find(folder, word, 1, true) then
			score = 1
		else
			return nil
		end
		total += score
	end
	table.sort(hits, function(a, b) return a.from < b.from end)
	return { score = total, hits = hits }
end

local function find(query)
	local words = string.split(string.lower(query), " ")
	for i = #words, 1, -1 do
		if words[i] == "" then table.remove(words, i) end
	end
	local found = {}
	for index, item in items do
		local result = match(item, words)
		if result then
			result.index = index
			table.insert(found, result)
		end
	end
	table.sort(found, function(a, b)
		if a.score ~= b.score then return a.score > b.score end
		return a.index < b.index
	end)
	return found
end

local function add(ui, key, parent, tag, class, text)
	ui.el(key, parent, tag)
	if class then ui.classes(key, class) end
	if text then ui.text(key, text) end
end

local function drawTitle(ui, row, title, hits)
	local key = row .. "/title"
	add(ui, key, row, "span", "title")
	local at, part = 1, 0
	local function piece(from, to, class)
		if to < from then return end
		part += 1
		add(ui, key .. "/" .. part, key, "span", class, string.sub(title, from, to))
	end
	for _, hit in hits do
		if hit.from >= at then
			piece(at, hit.from - 1)
			piece(hit.from, hit.to, "hit")
			at = hit.to + 1
		end
	end
	piece(at, #title)
end

local function select(ui, position)
	if #order == 0 then return end
	local old = "row" .. selected
	selected = math.clamp(position, 1, math.min(#order, SHOWN))
	ui.classes(old, "row")
	ui.attr(old, "aria-selected", "false")
	local new = "row" .. selected
	ui.classes(new, "row selected")
	ui.attr(new, "aria-selected", "true")
	ui.scroll_into_view(new, "nearest")
end

local function draw(ui, query)
	order = find(query)
	selected = 1
	add(ui, "list", "sheet", "div", "list")
	ui.attr("list", "role", "listbox")
	if #order == 0 then
		add(ui, "none", "list", "div", "note", "No sessions match")
		return
	end
	for position = 1, math.min(#order, SHOWN) do
		local result = order[position]
		local item = items[result.index]
		local key = "row" .. position
		add(ui, key, "list", "div", "row")
		ui.attr(key, "role", "option")
		ui.bind(key, "click")
		drawTitle(ui, key, item.title, result.hits)
		if item.folder then add(ui, key .. "/folder", key, "span", "folder", item.folder) end
		add(ui, key .. "/detail", key, "span", "detail", item.detail)
	end
	if #order > SHOWN then
		add(ui, "more", "list", "div", "note", `{#order - SHOWN} more. Keep typing to narrow the list.`)
	end
	select(ui, 1)
end

local function open(ui, position)
	local result = order[position]
	if result then ui.send("sheet", "open", tostring(result.index)) end
end

return {
	mount = function(ui, model)
		items = model.items
		add(ui, "scrim", "", "div", "scrim")
		ui.bind("scrim", "click")
		add(ui, "sheet", "scrim", "div", "sheet")
		ui.attr("sheet", "role", "dialog")
		ui.attr("sheet", "aria-label", "Search omp sessions")
		add(ui, "field", "sheet", "input", "field")
		ui.attr("field", "type", "text")
		ui.attr("field", "placeholder", "Search sessions by title or project")
		ui.attr("field", "aria-label", "Search sessions by title or project")
		ui.bind("field", "input")
		for chord, action in { up = "up", down = "down", enter = "open" } do
			ui.shortcut("field", chord, action)
		end
		draw(ui, "")
		-- A layer may take focus from a pane, and gives it back when it closes.
		ui.layer("scrim", "modal", { focus = "field" })
	end,
	event = function(ui, ev)
		if ev.ev == "input" then
			ui.remove("list")
			draw(ui, ev.value)
		elseif ev.ev == "shortcut" then
			if ev.value == "open" then
				open(ui, selected)
			else
				select(ui, selected + (if ev.value == "down" then 1 else -1))
			end
		elseif ev.ev == "click" then
			local position = string.match(ev.key, "^row(%d+)$")
			if position then
				open(ui, tonumber(position))
			elseif ev.target == "scrim" then
				ui.send("sheet", "close", "")
			end
		end
	end,
}
