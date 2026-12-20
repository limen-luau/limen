--!strict
-- Fixture stream reader for tests/reader-process.luau.
--
--   lune run tests/fixtures/pull/reader.luau <mode>
--
-- Modes:
--   lock-step          answers every line with a JSON array, keeping count state
--   passthrough        parses each JSON line as an event or array of events
--   exit-early         answers line 1 with [], then exits with code 17 on line 2
--   exit-immediately   exits with code 7 before reading any line
--   not-array          prints a JSON object instead of an array
--   not-json           prints plain text instead of JSON
--   hang               reads a line and never answers

local runtime = require("@runtime")

local mode = runtime.args[1] or "lock-step"

if mode == "exit-immediately" then
	runtime.exit(7)
end

local seen = 0
while true do
	local line = runtime.readLine()
	if line == nil then
		break
	end
	seen += 1
	if mode == "lock-step" then
		if line == "skip" then
			runtime.print("[]")
		elseif line == "two" then
			runtime.print(runtime.jsonEncode(runtime.jsonArray({
				{ kind = "text", text = "first" },
				{ kind = "text", text = "second" },
			})))
		elseif line == "count" then
			runtime.print(runtime.jsonEncode(runtime.jsonArray({
				{ kind = "text", text = `seen {seen}` },
			})))
		else
			runtime.print(runtime.jsonEncode(runtime.jsonArray({
				{ kind = "text", text = `{seen}:{line}` },
			})))
		end
	elseif mode == "passthrough" then
		local ok, decoded = pcall(runtime.jsonDecode, line)
		if ok and typeof(decoded) == "table" then
			local tbl = decoded :: any
			if tbl[1] ~= nil or next(tbl) == nil then
				runtime.print(runtime.jsonEncode(runtime.jsonArray(tbl)))
			else
				runtime.print(runtime.jsonEncode(runtime.jsonArray({ tbl })))
			end
		else
			runtime.print("[]")
		end
	elseif mode == "exit-early" then
		if seen == 1 then
			runtime.print("[]")
		else
			runtime.exit(17)
		end
	elseif mode == "not-array" then
		runtime.print('{"kind":"text","text":"not an array"}')
	elseif mode == "not-json" then
		runtime.print("not valid json at all")
	elseif mode == "hang" then
		runtime.sleep(60)
	end
end
