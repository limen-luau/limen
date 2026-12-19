--!strict
-- The one reader of `git status` shared by the workflow engine and the gates:
-- reads `git status --porcelain=v1 -z`, where git never quotes a path, so a
-- name holding a space, a quote or a non-ASCII letter reads as it is, and a
-- rename or copy reads as its new path alone. Pure Luau: the runner is given.

export type Entry = { code: string, path: string }
export type Runner = (program: string, args: { string }) -> { ok: boolean, stdout: string }

local status = {}

-- Parses the NUL-separated output of `git status --porcelain=v1 -z`.
function status.parse(output: string): { Entry }
	local parts = string.split(output, "\0")
	local entries: { Entry } = {}
	local index = 1
	while index <= #parts do
		local item = parts[index]
		if #item > 3 then
			local code = string.sub(item, 1, 2)
			table.insert(entries, { code = code, path = string.sub(item, 4) })
			-- A rename or copy is followed by the path it came from.
			if string.find(code, "[RC]") then
				index += 1
			end
		end
		index += 1
	end
	return entries
end

-- Runs `git status --porcelain=v1 -z` in `dir` with `args`, returning each
-- entry as its two-letter code and its path, or nil when git fails.
function status.read(run: Runner, dir: string, args: { string }): { Entry }?
	local full = { "-C", dir, "status", "--porcelain=v1", "-z" }
	table.move(args, 1, #args, #full + 1, full)
	local result = run("git", full)
	if not result.ok then
		return nil
	end
	return status.parse(result.stdout)
end

return table.freeze(status)
