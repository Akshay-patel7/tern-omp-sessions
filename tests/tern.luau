local events, overrides, commands, store, scans, timers = {}, {}, {}, {}, {}, {}
local function node(kind, p, c) return { kind = kind, p = p, c = c } end
local tern = {
	plugin = { id = "omp-sessions" }, chrome = { refresh = function() end },
	ui = {
		node = node,
		button = function(text, props) props.text = text return node("button", props) end,
		span = function(text) return { text = text } end,
		text = function(spans) return node("text", { spans = spans }) end,
		col = function(children) return node("col", {}, children) end,
	}, log = { warn = function() end },
	kv = { get = function(k) return store[k] end, set = function(k, v) store[k] = v end },
	on = function(k, callback) events[k] = callback end,
	override = function(k, callback) overrides[k] = callback end,
	command = function(cmd) commands[cmd.id] = cmd.run end,
	getenv = function() return "/home" end, now = function() return 0 end,
	json = { encode = function(data) return data end, decode = function(data) return data end },
	process = { run = function(_, _, callback) table.insert(scans, callback) end },
	timer = function(delay, callback) timers[delay] = callback end,
	fs = { exists = function(path) return path ~= "/gone/." and path ~= "/missing.jsonl" end },
}
local first = { id = "a", title = "Shared", cwd = "/demo", path = "/a", mtime = 1 }
local second = { id = "b", title = "Shared", cwd = "/demo", path = "/b", mtime = os.time() }
local disk = { history = { second, first }, panes = { ["11"] = "a" } }
local target = { pane = 11, session = 1, kind = "agent", state = "idle", title = "Shared", cwd = "/demo", tab = 1 }
local other = { pane = 12, session = 1, kind = "agent", state = "idle", title = "Shared", tab = 1 }
local agents = { target, other }
local focused, locked, draft, closeMode, closedPane, launch = 11, false, "", nil, nil, nil
local editorPath, toastTitle = "dock/composer/composer/line/input", nil
local picker, choose
local cx = {
	agents = { list = function() return agents end },
	session = {
		focused = function() return focused end,
		tabs = function() return { { id = 1, session = 1 } } end,
		sessions = function() return { { id = 1, locked = locked } } end,
		pane = function(_, pane)
			for _, a in agents do if a.pane == pane then return a end end
		end,
		surface = function(_, pane, opts)
			if opts.root and opts.root ~= editorPath then return nil end
			return {
				surface = { role = if pane == 11 then "omp.session" else "foreign.chat" },
				main = { k = "editor", p = { text = draft } },
			}
		end,
	},
	sessions = { current = function() return { id = 1 } end },
	canvas = { list = function() return {} end },
	layout = {
		focus = function(_, pane) focused = pane end,
		new_tab = function(_, spec) launch = spec return 13 end,
	},
	command = function(_, name)
		assert(name == "close_pane")
		if closeMode == "error" then error("native close failed") end
		if closeMode == "dialog" then return end
		closedPane = focused
		agents = { other }
	end,
	pick = function(_, opts)
		picker = opts.items
		return { next = function(_, callback) choose = callback end }
	end,
	toast = function(_, _, title) toastTitle = title end,
}
local function finishScan(data)
	local callback = table.remove(scans, 1)
	assert(callback, "No scan pending")
	callback({ status = 0, stdout = data }, cx)
end
