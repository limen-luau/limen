--!strict
-- Published change reader for pack checks (`require("@limen/changes")`).
-- Reports changed files with 1-based added lines between a base commit and
-- the working tree (committed and uncommitted together, renames followed,
-- binary files skipped) and lists non-merge commits between base and HEAD.

local glob = require("./glob")
local runtime = require("./runtime")

export type AddedLine = {
	line: number,
	text: string,
}

export type FileStatus = "added" | "modified" | "renamed" | "deleted" | "untracked"

export type ChangedFile = {
	path: string,
	oldPath: string?,
	status: FileStatus,
	added: { AddedLine },
}

export type Commit = {
	sha: string,
	subject: string,
	body: string,
	message: string,
}

export type ChangeSet = {
	files: { ChangedFile },
	commits: { Commit },
}

-- Worktree-internal folder excluded from change reporting.
local OWN = ".limen/"
local BINARY_SCAN_BYTES = 8000

local changes = {}

local function git(worktree: string, args: { string }): (string?, string?)
	local full = {
		"-C",
		worktree,
		"-c",
		"core.quotepath=false",
		"-c",
		"diff.noprefix=false",
		"-c",
		"diff.mnemonicPrefix=false",
	}
	table.move(args, 1, #args, #full + 1, full)
	local result = runtime.run("git", full)
	if not result.ok then
		local err = (string.gsub(result.stderr, "%s+$", ""))
		if err == "" then
			err = `git exited {result.code}`
		end
		return nil, err
	end
	return result.stdout, nil
end

type TrackedMeta = {
	path: string,
	oldPath: string?,
	status: FileStatus,
}

local function parseNameStatus(output: string): { TrackedMeta }
	local parts = string.split(output, "\0")
	local entries: { TrackedMeta } = {}
	local index = 1
	while index <= #parts do
		local rawStatus = parts[index]
		if rawStatus == "" then
			index += 1
			continue
		end
		local code = string.sub(rawStatus, 1, 1)
		if code == "R" or code == "C" then
			local oldPath = parts[index + 1] or ""
			local newPath = parts[index + 2] or ""
			index += 3
			if newPath ~= "" then
				local status: FileStatus = if code == "R" then "renamed" else "added"
				table.insert(entries, {
					path = newPath,
					oldPath = if code == "R" then oldPath else nil,
					status = status,
				})
			end
		else
			local path = parts[index + 1] or ""
			index += 2
			if path ~= "" then
				local status: FileStatus = if code == "A"
					then "added"
					elseif code == "D" then "deleted"
					else "modified"
				table.insert(entries, {
					path = path,
					status = status,
				})
			end
		end
	end
	return entries
end

local function parseBinaryPaths(output: string): { [string]: boolean }
	local parts = string.split(output, "\0")
	local binaries: { [string]: boolean } = {}
	local index = 1
	while index <= #parts do
		local item = parts[index]
		if item == "" then
			index += 1
			continue
		end
		local addStr, delStr, rest = string.match(item, "^(%S+)\t(%S+)\t(.*)$")
		if not addStr or not delStr or not rest then
			index += 1
			continue
		end
		local targetPath: string
		if rest == "" then
			targetPath = parts[index + 2] or ""
			index += 3
		else
			targetPath = rest
			index += 1
		end
		if addStr == "-" and delStr == "-" and targetPath ~= "" then
			binaries[targetPath] = true
		end
	end
	return binaries
end

type ParsedDiffBlock = {
	binary: boolean,
	added: { AddedLine },
}

local function parseDiffBlocks(output: string): { ParsedDiffBlock }
	local blocks: { ParsedDiffBlock } = {}
	local current: ParsedDiffBlock? = nil
	local inHunk = false
	local nextLine = 0
	local remaining = 0
	local normalized = string.gsub(output, "\r\n", "\n")
	for line in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		if string.sub(line, 1, 11) == "diff --git " then
			local block: ParsedDiffBlock = { binary = false, added = {} }
			table.insert(blocks, block)
			current = block
			inHunk = false
			nextLine = 0
			remaining = 0
		elseif current then
			if not inHunk then
				if string.sub(line, 1, 13) == "Binary files " or line == "GIT binary patch" then
					current.binary = true
				else
					local startStr, countStr = string.match(line, "^@@ %-%d+,?%d* %+(%d+),?(%d*) @@")
					if startStr then
						inHunk = true
						nextLine = tonumber(startStr) :: number
						remaining = if countStr == "" then 1 else (tonumber(countStr) :: number)
					end
				end
			else
				local startStr, countStr = string.match(line, "^@@ %-%d+,?%d* %+(%d+),?(%d*) @@")
				if startStr then
					nextLine = tonumber(startStr) :: number
					remaining = if countStr == "" then 1 else (tonumber(countStr) :: number)
				elseif remaining > 0 then
					local prefix = string.sub(line, 1, 1)
					if prefix == "+" then
						table.insert(current.added, { line = nextLine, text = string.sub(line, 2) })
						nextLine += 1
						remaining -= 1
					elseif prefix == " " then
						nextLine += 1
						remaining -= 1
					end
				end
			end
		end
	end
	return blocks
end

local function isBinaryContent(content: string): boolean
	return string.find(string.sub(content, 1, BINARY_SCAN_BYTES), "\0", 1, true) ~= nil
end

local function splitAddedLines(content: string): { AddedLine }
	if content == "" then
		return {}
	end
	local normalized = string.gsub(content, "\r\n", "\n")
	if string.sub(normalized, -1) == "\n" then
		normalized = string.sub(normalized, 1, -2)
	end
	local out: { AddedLine } = {}
	local number = 0
	for text in string.gmatch(normalized .. "\n", "([^\n]*)\n") do
		number += 1
		table.insert(out, { line = number, text = text })
	end
	return out
end

local function matchesGlobs(compiled: { glob.Glob }?, path: string): boolean
	if not compiled or #compiled == 0 then
		return true
	end
	return glob.matchesAny(compiled, path)
end

-- Returns every changed non-binary file between `base` and the working tree
-- of `worktree`, committed and uncommitted together, with 1-based added lines.
function changes.files(worktree: string, base: string, globs: { string }?): ({ ChangedFile }?, string?)
	local compiled = if globs and #globs > 0 then glob.compileAll(globs) else nil
	local normTree = (string.gsub(string.gsub(worktree, "\\", "/"), "/+$", ""))

	local nameStatusOut, nsErr = git(normTree, { "diff", "--name-status", "-z", "-M", "--no-ext-diff", base })
	if nameStatusOut == nil then
		return nil, nsErr
	end
	local numstatOut, numErr = git(normTree, { "diff", "--numstat", "-z", "-M", "--no-ext-diff", base })
	if numstatOut == nil then
		return nil, numErr
	end
	local patchOut, patchErr = git(normTree, { "diff", "-U0", "-M", "--no-color", "--no-ext-diff", base })
	if patchOut == nil then
		return nil, patchErr
	end
	local untrackedOut, unErr = git(normTree, { "ls-files", "--others", "--exclude-standard", "-z" })
	if untrackedOut == nil then
		return nil, unErr
	end

	local metas = parseNameStatus(nameStatusOut :: string)
	local binaries = parseBinaryPaths(numstatOut :: string)
	local blocks = parseDiffBlocks(patchOut :: string)

	local out: { ChangedFile } = {}
	local seen: { [string]: boolean } = {}

	for index, meta in metas do
		local block = blocks[index]
		local isBinary = binaries[meta.path] == true or (block ~= nil and block.binary)
		seen[meta.path] = true
		if string.sub(meta.path, 1, #OWN) ~= OWN and not isBinary and matchesGlobs(compiled, meta.path) then
			local added: { AddedLine } = if meta.status == "deleted" or not block then {} else block.added
			table.insert(out, {
				path = meta.path,
				oldPath = meta.oldPath,
				status = meta.status,
				added = added,
			})
		end
	end

	for _, path in string.split(untrackedOut :: string, "\0") do
		if path ~= "" and not seen[path] and string.sub(path, 1, #OWN) ~= OWN and matchesGlobs(compiled, path) then
			seen[path] = true
			local fullPath = `{normTree}/{path}`
			if runtime.isFile(fullPath) then
				local content = runtime.readFile(fullPath)
				if not isBinaryContent(content) then
					local entry: ChangedFile = {
						path = path,
						status = "untracked",
						added = splitAddedLines(content),
					}
					table.insert(out, entry)
				end
			end
		end
	end

	table.sort(out, function(a: ChangedFile, b: ChangedFile): boolean
		return a.path < b.path
	end)
	return out, nil
end

-- Returns non-merge commits in `base..head` (defaulting `head` to `HEAD`)
-- with commit SHA, subject, trimmed body, and full normalized message.
function changes.commits(worktree: string, base: string, head: string?): ({ Commit }?, string?)
	local normTree = (string.gsub(string.gsub(worktree, "\\", "/"), "/+$", ""))
	local tip = if head and head ~= "" then head else "HEAD"
	local raw, err = git(normTree, { "log", "--no-merges", "--format=%H%x1f%s%x1f%b%x1e", `{base}..{tip}` })
	if raw == nil then
		return nil, err
	end
	local out: { Commit } = {}
	for record in string.gmatch(raw :: string, "([^\30]+)") do
		local sha, subject, body = string.match(record, "^%s*(%x+)\31([^\31]*)\31(.*)$")
		if sha then
			local normSubject = (string.gsub(subject :: string, "\r\n", "\n"))
			local normBody = (string.gsub(body :: string, "\r\n", "\n"))
			normBody = (string.gsub(normBody, "%s+$", ""))
			local message = if normBody ~= "" then `{normSubject}\n\n{normBody}` else normSubject
			table.insert(out, {
				sha = sha :: string,
				subject = normSubject,
				body = normBody,
				message = message,
			})
		end
	end
	return out, nil
end

-- Convenience reader returning both changed files and commits since `base`.
function changes.read(worktree: string, base: string, globs: { string }?, head: string?): (ChangeSet?, string?)
	local files, fileErr = changes.files(worktree, base, globs)
	if not files then
		return nil, fileErr
	end
	local commitList, commitErr = changes.commits(worktree, base, head)
	if not commitList then
		return nil, commitErr
	end
	return {
		files = files,
		commits = commitList,
	}, nil
end

return table.freeze(changes)
