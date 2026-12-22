--!strict
-- Fixture post-session report plug for tests/reported-model.luau.
--
--   lune run tests/fixtures/pull/report.luau <mode> [args...]
--
-- Modes:
--   models <m1> [m2 ...]   prints {"models":[...]} after verifying stdin JSONL
--   empty                  prints {}
--   fail                   exits with code 2
--   bad-json               prints non-JSON text and exits 0
--   bad-models             prints {"models":"not-an-array"} and exits 0
--   echo-home <home>       verifies `{home}` expanded and stdin had events,
--                          then reads <home>/model.txt or prints {}

local runtime = require("@runtime")

local mode = runtime.args[1] or "empty"
local count = 0
while true do
	local line = runtime.readLine()
	if line == nil then
		break
	end
	if string.match(line, "%S") ~= nil then
		local ok, decoded = pcall(runtime.jsonDecode, line)
		if not ok or typeof(decoded) ~= "table" then
			runtime.eprint("bad stdin json")
			runtime.exit(2)
		end
		count += 1
	end
end

if mode == "models" then
	local models: { string } = {}
	for index = 2, #runtime.args do
		table.insert(models, runtime.args[index])
	end
	runtime.print(runtime.jsonEncode({ models = runtime.jsonArray(models) }))
elseif mode == "empty" then
	runtime.print("{}")
elseif mode == "fail" then
	runtime.eprint("simulated report failure")
	runtime.exit(2)
elseif mode == "bad-json" then
	runtime.print("not-json-at-all")
elseif mode == "bad-models" then
	runtime.print('{"models":"not-an-array"}')
elseif mode == "echo-home" then
	local home = runtime.args[2] or ""
	if home == "" or string.find(home, "{home}", 1, true) ~= nil or count == 0 then
		runtime.eprint("missing home or events")
		runtime.exit(2)
	end
	local marker = `{home}/model.txt`
	if runtime.isFile(marker) then
		local model = (string.gsub(runtime.readFile(marker), "%s+$", ""))
		runtime.print(runtime.jsonEncode({ models = runtime.jsonArray({ model }) }))
	else
		runtime.print("{}")
	end
end
runtime.exit(0)
