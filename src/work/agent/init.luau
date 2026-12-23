--!strict
-- The agent nodes that work in a run's target. Each pauses the run for a
-- client: it opens a workspace and a packet, any client that can run a shell
-- command and edit files works it through `limen work`, and the node closes on
-- what the client left, whether or not the client said it was done.
--
--   session   works in the run's target as the node's role: in the run's
--             worktree when the role may read all of it, else in a
--             materialized workspace holding only what the role may read
--   handoff   condenses what an earlier node changed into a typed handoff,
--             in a folder holding only the inputs the node declares
--
-- Nothing here trusts the client. A client that writes outside what its role
-- owns is caught by the ownership gate in a worktree, and has nothing copied
-- back from a workspace; a commit it makes itself is undone, its changes
-- kept, so only the system commits, from the commit plan; and a role that may
-- not read part of the target works where that part does not exist.
--
-- The packet is rendered from its data alone, and its data from the run's
-- state, so a run's directory renders every packet it gave again, byte for
-- byte. It names no client and none of a client's tools.

local briefs = require("@brief")
local clearance = require("@scope/clearance")
local commitRules = require("@conventions/commits")
local glob = require("@scope/glob")
local planCheck = require("@conventions/plan")
local notes = require("@notes")
local record = require("@planning/record")
local schema = require("@schema")
local scope = require("@scope")
local silo = require("@work/silo")
local launch = require("@workflow/launch")
local workflow = require("@workflow/types")
local workspace = require("@workspace")

type Ctx = workflow.AgentContext
type Result = workflow.Result
type Opened = workflow.Opened
type Packet = { [string]: any }

local nodes = {}

-- The folder limen keeps in a worktree or workspace: the packet, commit plan,
-- handoffs, and a client's word that it is done, under .limen/local/run/. The
-- whole .limen/ ignores itself, so git never shows it.
local OWN_ROOT = ".limen"
local OWN = ".limen/local/run"
local PLAN = planCheck.PLAN
local HANDOFF = `{OWN}/handoff.json`

-- The packet format's version: 2 adds committing instructions, 3 adds held,
-- inherited and told, 4 adds prior commits on the branch, 5 adds the
-- finishing note's forbidden class and the handoff's clearance word run, 6
-- adds role pack guides, 7 adds provenance under sources, 8 adds from
-- and to on told, 9 adds the client refusal line on reopened packets, 10
-- prints brief commands verbatim with the exact-form instruction, and 11
-- adds seated pack guides and their provenance size.
nodes.PACKET = 11

-- What a version 1 packet said about committing, kept so such a packet renders
-- again byte for byte from its run directory.
nodes.COMMIT_PLAN = table.freeze({
	"Do not commit, and run no git command that writes: the system commits, from your plan, once the checks pass.",
	"When the work is done, write the commit plan to the file named below, holding the commits to make, in order:",
	"",
	'    { "commits": [{ "message": "<the whole commit message>", "files": ["<path>", "..."] }] }',
	"",
	"Every file you changed belongs to exactly one commit, whole, by its path relative to the workspace. Name no file you did not change.",
	"Write each message as Conventional Commits, `<type>: <summary>` with the summary an instruction, and with no trailer or line naming a tool or a model: the person landing it is its author.",
})

-- What a session that receives handoffs and has no brief is asked to do.
nodes.RECEIVED = "Update the files you own so they say what the handoffs say the change does. They are all you are given of it: read what you need of what you own, and nothing more."

-- This repository's limen, for the commands a packet names: the one running
-- the node, wherever the run's targets are.
local LIMEN = (function(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	local here = string.match(source, "^(.*)/src/work/agent") or "."
	return `{here}/limen.luau`
end)()

local function fail(summary: string, feedback: { string }?): Result
	return { ok = false, summary = summary, feedback = feedback }
end

local function join(dir: string, path: string): string
	if string.match(path, "^%a:") or string.match(path, "^/") then
		return path
	end
	return `{dir}/{path}`
end

-- A word as a shell reads it: quoted when it holds anything but plain characters.
local function word(text: string): string
	if string.match(text, "^[%w_%./:@=+,-]+$") then
		return text
	end
	return `"{(string.gsub(text, '"', '\\"'))}"`
end

local function command(ctx: Ctx, args: { string }): string
	local words = { word(ctx.tools.executable), "run", word(LIMEN) }
	for _, arg in args do
		table.insert(words, word(arg))
	end
	return table.concat(words, " ")
end

local function git(ctx: Ctx, dir: string, args: { string }): (string?, string?)
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	local result = ctx.tools.run("git", full)
	if not result.ok then
		return nil, (string.gsub(result.stderr .. result.stdout, "%s+$", ""))
	end
	return (string.gsub(result.stdout, "%s+$", "")), nil
end

local function lines(text: string): { string }
	local out = {}
	for line in string.gmatch(text, "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

-- The run's target: the recorded target file, else located by id.
local function targetOf(ctx: Ctx): (schema.Target?, string?, string?, string?, string?)
	local targetFile, id = schema.locate.forRun(ctx.run, ctx.state, nil, ctx.inputs)
	if not targetFile then
		return nil, id, nil, nil, nil
	end
	local target, issues, sha = schema.load.target(targetFile)
	if not target then
		return nil, id, targetFile, `target {tostring(id)}: {table.concat(issues, "; ")}`, nil
	end
	return target, target.id, targetFile, nil, sha
end

local function activePacksOf(ctx: Ctx, target: schema.Target, targetFile: string): (schema.ActivePacks?, string?)
	local active, issues = schema.load.activePacks(target, {
		root = ctx.run.root,
		packs = if ctx.tools.isDir(`{ctx.run.root}/packs`) then nil else schema.locate.limenPacks(),
		targetFile = targetFile,
	})
	if not active then
		return nil, `pack for {target.id}: {table.concat(issues, "; ")}`
	end
	return active, nil
end

local function packOf(ctx: Ctx, target: schema.Target, targetFile: string): (schema.LoadedPack?, string?)
	local loaded, issues = scope.packFor(target, nil, { root = ctx.run.root, targetFile = targetFile })
	if not loaded then
		return nil, `pack for {target.id}: {table.concat(issues, "; ")}`
	end
	return loaded, nil
end

local function roleOf(loaded: schema.LoadedPack, id: string?): schema.Role?
	for _, role in loaded.roles do
		if role.id == id then
			return role
		end
	end
	return nil
end

local function isMarkdown(path: string): boolean
	local lower = string.lower(path)
	return string.sub(lower, -3) == ".md" or string.sub(lower, -9) == ".markdown"
end

-- Every file under `dir`, relative and sorted, for matching globs in reads.pack.
local function packFiles(tools: workflow.Tools, dir: string): { string }
	local out: { string } = {}
	local function walk(at: string, prefix: string)
		for _, name in tools.listDir(at) do
			local path = `{at}/{name}`
			if tools.isDir(path) then
				walk(path, `{prefix}{name}/`)
			elseif tools.isFile(path) then
				table.insert(out, `{prefix}{name}`)
			end
		end
	end
	if tools.isDir(dir) then
		walk(dir, "")
	end
	table.sort(out)
	return out
end

-- Resolves every entry in `role.reads.pack` across `loaded.layers` (later
-- layers winning), returning Markdown guides with their pack path and text,
-- plus each guide's origin hashed from the bytes read once.
local function guidesOf(ctx: Ctx, loaded: schema.LoadedPack, role: schema.Role): ({ { path: string, text: string } }?, { schema.FileOrigin }?, string?)
	local tools = ctx.tools
	local guides: { { path: string, text: string } } = {}
	local origins: { schema.FileOrigin } = {}
	local seen: { [string]: boolean } = {}
	for _, entry in role.reads.pack do
		if string.find(entry, "[*?]") then
			local byPath: { [string]: { layer: schema.Layer, full: string } } = {}
			for _, layer in loaded.layers do
				for _, rel in packFiles(tools, layer.dir) do
					if scope.glob.match(entry, rel) then
						byPath[rel] = { layer = layer, full = `{layer.dir}/{rel}` }
					end
				end
			end
			local matched: { string } = {}
			for rel in byPath do
				table.insert(matched, rel)
			end
			table.sort(matched)
			if #matched == 0 then
				return nil, nil, `role {role.id}: reads.pack entry {entry} matches no file in pack {loaded.pack.id}`
			end
			for _, rel in matched do
				if isMarkdown(rel) and not seen[rel] then
					seen[rel] = true
					local hit = byPath[rel]
					local text = tools.readFile(hit.full)
					table.insert(guides, { path = rel, text = text })
					table.insert(origins, {
						pack = hit.layer.id,
						version = hit.layer.version,
						file = rel,
						sha256 = tools.sha256(text),
						source = hit.layer.source,
						commit = hit.layer.commit,
					})
				end
			end
		else
			local found: { layer: schema.Layer, full: string }? = nil
			for index = #loaded.layers, 1, -1 do
				local layer = loaded.layers[index]
				local candidate = `{layer.dir}/{entry}`
				if tools.isFile(candidate) then
					found = { layer = layer, full = candidate }
					break
				end
			end
			if not found then
				return nil, nil, `role {role.id}: reads.pack names {entry}, which does not exist in pack {loaded.pack.id}`
			end
			if isMarkdown(entry) and not seen[entry] then
				seen[entry] = true
				local hit = found :: { layer: schema.Layer, full: string }
				local text = tools.readFile(hit.full)
				table.insert(guides, { path = entry, text = text })
				table.insert(origins, {
					pack = hit.layer.id,
					version = hit.layer.version,
					file = entry,
					sha256 = tools.sha256(text),
					source = hit.layer.source,
					commit = hit.layer.commit,
				})
			end
		end
	end
	return guides, origins, nil
end

type PackGuidePacket = {
	pack: string,
	id: string,
	path: string,
	claim: string,
	text: string,
}

type SeatedGuidePacket = {
	seat: string,
	pack: string,
	id: string,
	path: string,
	claim: string,
	text: string,
}

type GuideOriginEntry = {
	seat: string?,
	id: string?,
	pack: string,
	version: string,
	file: string,
	sha256: string,
	bytes: number?,
	source: string?,
	commit: string?,
}

-- Loads every seated pack of `target` without personal user layers.
local function seatsOf(ctx: Ctx, target: schema.Target?, targetFile: string?): ({ schema.LoadedSeat }?, string?)
	if not target or not target.seats or next(target.seats) == nil then
		return {}, nil
	end
	local loadedSeats, seatIssues = schema.load.seats(target, {
		root = ctx.run.root,
		packs = if ctx.tools.isDir(`{ctx.run.root}/packs`) then nil else schema.locate.limenPacks(),
		targetFile = targetFile,
	})
	if not loadedSeats then
		return nil, table.concat(seatIssues, "; ")
	end
	return loadedSeats, nil
end

-- Collects guides declared by the target's composed pack (in layer order) and
-- then active guides from seated packs (in seat-key then manifest order),
-- ensuring a guide already embedded appears only once.
local function packAndSeatedGuidesOf(
	loaded: schema.LoadedPack?,
	loadedSeats: { schema.LoadedSeat },
	roleOrigins: { schema.FileOrigin }?
): ({ PackGuidePacket }, { GuideOriginEntry }, { SeatedGuidePacket }, { GuideOriginEntry }, number)
	local packGuides: { PackGuidePacket } = {}
	local packOrigins: { GuideOriginEntry } = {}
	local seatedGuides: { SeatedGuidePacket } = {}
	local seatedOrigins: { GuideOriginEntry } = {}
	local seenPackId: { [string]: boolean } = {}
	local seenPackFile: { [string]: boolean } = {}
	local targetLayerIds: { [string]: boolean } = {}
	local targetGuideIds: { [string]: boolean } = {}

	for _, origin in roleOrigins or {} do
		seenPackFile[`{origin.pack}:{origin.file}`] = true
	end

	if loaded then
		for _, layer in loaded.layers do
			targetLayerIds[layer.id] = true
		end
		for _, guide in loaded.guides do
			local packIdKey = `{guide.pack}/{guide.id}`
			local packFileKey = `{guide.pack}:{guide.file}`
			targetGuideIds[guide.id] = true
			if seenPackId[packIdKey] or seenPackFile[packFileKey] then
				continue
			end
			seenPackId[packIdKey] = true
			seenPackFile[packFileKey] = true
			local bytes = #guide.text
			table.insert(packGuides, {
				pack = guide.pack,
				id = guide.id,
				path = guide.path,
				claim = guide.claim,
				text = guide.text,
			})
			table.insert(packOrigins, {
				id = guide.id,
				pack = guide.pack,
				version = guide.version,
				file = guide.file,
				sha256 = guide.sha256,
				bytes = bytes,
				source = guide.source,
				commit = guide.commit,
			})
		end
	end

	local totalSeatedBytes = 0
	for _, loadedSeat in loadedSeats do
		for _, guide in loadedSeat.pack.guides do
			local packIdKey = `{guide.pack}/{guide.id}`
			local packFileKey = `{guide.pack}:{guide.file}`
			if seenPackId[packIdKey] or seenPackFile[packFileKey] or (targetLayerIds[guide.pack] and targetGuideIds[guide.id]) then
				continue
			end
			seenPackId[packIdKey] = true
			seenPackFile[packFileKey] = true
			local bytes = #guide.text
			totalSeatedBytes += bytes
			table.insert(seatedGuides, {
				seat = loadedSeat.key,
				pack = guide.pack,
				id = guide.id,
				path = guide.path,
				claim = guide.claim,
				text = guide.text,
			})
			table.insert(seatedOrigins, {
				seat = loadedSeat.key,
				id = guide.id,
				pack = guide.pack,
				version = guide.version,
				file = guide.file,
				sha256 = guide.sha256,
				bytes = bytes,
				source = guide.source,
				commit = guide.commit,
			})
		end
	end
	return packGuides, packOrigins, seatedGuides, seatedOrigins, totalSeatedBytes
end

-- The run's worktree: from the shared state, else from the run's saved state
-- for a node given an empty state, else where the worktree node puts it.
local function worktreeOf(ctx: Ctx, target: schema.Target?): any
	if typeof(ctx.state.worktree) == "table" then
		return ctx.state.worktree
	end
	local stateFile = if typeof(ctx.run.dir) == "string" and ctx.run.dir ~= "" then `{ctx.run.dir}/state.json` else nil
	if stateFile and ctx.tools.isFile(stateFile) then
		local ok, cp = pcall(ctx.tools.jsonDecode, ctx.tools.readFile(stateFile))
		if ok and typeof(cp) == "table" and typeof((cp :: any).state) == "table" and typeof((cp :: any).state.worktree) == "table" then
			return (cp :: any).state.worktree
		end
	end
	if not target then
		return nil
	end
	local checkout = workspace.normalize(join(ctx.run.root, target.path))
	local worktreesRoot = workspace.worktreesOf(checkout, target, ctx.tools.env)
	if not worktreesRoot then
		return nil
	end
	local dir = `{worktreesRoot}/{ctx.run.id}`
	if not ctx.tools.isDir(dir) then
		return nil
	end
	local pins: { [string]: any } = ctx.run.pins or {}
	return {
		dir = dir,
		checkout = checkout,
		branch = pins.branch,
		base = pins.base,
		commit = pins.base,
		env = workspace.envFor(target.env, dir, {
			bin = target.bin,
			checkout = checkout,
			os = ctx.tools.os,
			env = ctx.tools.env,
		}),
	}
end

-- What a client would read as instructions from above a directory: what the
-- run's launcher pinned, else what every client pack and the target's pack name.
local function upwardOf(ctx: Ctx, loaded: schema.LoadedPack): ({ workspace.Upward }, { string })
	local pins = ctx.run.harness
	if pins then
		return pins.upward, if pins.userConfig then { pins.userConfig } else {}
	end
	local launchers = schema.load.allClientLaunchers(ctx.run.root)
	for id, launcher in loaded.launchers do
		launchers[id] = launcher
	end
	return workspace.upwardOf(launchers, ctx.tools.env)
end

-- What the run's setup made in the worktree, as its setup node pinned it.
local function outputsOf(ctx: Ctx): { string }
	local pins: { [string]: any } = ctx.run.pins or {}
	return (pins.setup and pins.setup.outputs) or {}
end

-- Why an attempt may not write `path`: it exists already, and an attempt
-- never replaces another's files. Nil when it may.
local function taken(ctx: Ctx, path: string): string?
	if ctx.tools.isDir(path) or ctx.tools.isFile(path) then
		return `{path} already exists, and an attempt never replaces another's files`
	end
	return nil
end

-- A fresh directory for one attempt, outside any repository, or nil and why
-- when one by its name is there already.
local function freshDir(ctx: Ctx, kind: string): (string?, string?)
	local dir = `{ctx.tools.tempDir()}/limen/{ctx.run.id}/{kind}/{ctx.node.id}-{ctx.attempt}`
	local why = taken(ctx, dir)
	if why then
		return nil, why
	end
	return dir, nil
end

-- The checks a node's attempts are judged by, each with what it judges.
local function checksOf(ctx: Ctx): { { id: string, says: string } }
	local out = {}
	for _, id in ctx.node.checks or {} do
		local found: workflow.Node? = nil
		for _, node in ctx.run.workflow.nodes do
			if node.id == id then
				found = node
				break
			end
		end
		local says: string
		if found and typeof(found.claim) == "string" then
			says = found.claim :: string
		elseif found and typeof(found.run) == "string" then
			says = record.CLAIMS[found.run :: string] or `The check {found.run :: string} passes`
		else
			says = `The check {id} passes`
		end
		table.insert(out, { id = id, says = says })
	end
	return out
end

-- Whether any check on this node runs the gate named `kind` (built-in or script).
local function hasCheck(ctx: Ctx, kind: string): boolean
	for _, id in ctx.node.checks or {} do
		for _, node in ctx.run.workflow.nodes do
			if node.id == id then
				if typeof(node.run) == "string" then
					if node.run == kind then
						return true
					end
				elseif typeof(node.run) == "table" then
					for _, part in node.run :: { string } do
						if string.match(part, `[/\\]{kind}%.luau$`) or part == `{kind}.luau` then
							return true
						end
					end
				end
			end
		end
	end
	return false
end

-- Every note on the files a client may read, each once, in the order of the
-- files that bring it.
local function notesOn(ctx: Ctx, target: schema.Target, checkout: string, files: { string }, readFrom: string): { string }
	local all = notes.load(ctx.tools :: any, notes.dir(checkout, target))
	local out, seen = {}, {}
	for _, path in files do
		local file = `{readFrom}/{path}`
		local text = if ctx.tools.isFile(file) then ctx.tools.readFile(file) else nil
		for _, match in notes.forFile(all, path, text) do
			local key = `{match.note.id}#{match.anchor}`
			if not seen[key] then
				seen[key] = true
				table.insert(out, notes.render(match))
			end
		end
	end
	return out
end

local function limenRootFor(ctx: Ctx): string
	local norm = string.gsub(string.gsub(ctx.run.root, "\\", "/"), "/+$", "")
	if norm ~= "" and ctx.tools.isFile(`{norm}/limen.luau`) then
		return schema.locate.absolute(norm)
	end
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	source = string.match(source, '^%[string "(.*)"%]$') or source
	source = string.gsub(source, "^@", "")
	local here = string.match(source, "^(.*)/src/work/agent") or "."
	return schema.locate.absolute(here)
end

local function layersSource(tools: workflow.Tools, loaded: schema.LoadedPack): { any }
	local out = {}
	for _, layer in loaded.layers do
		table.insert(out, {
			id = layer.id,
			version = layer.version,
			folder = schema.locate.absolute(layer.dir),
			person = if layer.person then true else nil,
			source = layer.source,
			commit = layer.commit,
		})
	end
	return tools.jsonArray(out)
end

local function roleSource(tools: workflow.Tools, loaded: schema.LoadedPack, roleId: string?): { [string]: any }?
	if not roleId then
		return nil
	end
	local origin = loaded.roleOrigins[roleId]
	if not origin then
		return nil
	end
	local layers = {}
	for _, entry in origin.layers do
		table.insert(layers, {
			pack = entry.pack,
			version = entry.version,
			file = entry.file,
			sha256 = entry.sha256,
			source = entry.source,
			commit = entry.commit,
		})
	end
	return {
		id = roleId,
		pack = origin.pack,
		version = origin.version,
		file = origin.file,
		sha256 = origin.sha256,
		source = origin.source,
		commit = origin.commit,
		layers = tools.jsonArray(layers),
	}
end

local function policiesSource(tools: workflow.Tools, loaded: schema.LoadedPack, kinds: { string }): { [string]: any }?
	local out: { [string]: any } = {}
	local count = 0
	for _, kind in kinds do
		local composed = loaded.policies[kind]
		if composed and #composed.layers > 0 then
			local layers = {}
			for _, layer in composed.layers do
				table.insert(layers, {
					pack = layer.pack,
					version = layer.version,
					file = layer.file,
					sha256 = layer.sha256,
					source = layer.packSource,
					commit = layer.commit,
				})
			end
			out[kind] = tools.jsonArray(layers)
			count += 1
		end
	end
	return if count > 0 then out else nil
end

local function launcherSource(ctx: Ctx, loaded: schema.LoadedPack?): { [string]: any }?
	local harness = ctx.run.harness
	if not harness then
		return nil
	end
	if harness.pack and harness.packVersion then
		return {
			id = harness.id,
			pack = harness.pack,
			version = harness.packVersion,
			file = harness.file,
			sha256 = harness.sha256,
			source = harness.source,
			commit = harness.commit,
		}
	end
	local origin: schema.FileOrigin? = if loaded then loaded.launcherOrigins[harness.id] else nil
	if not origin then
		local own = schema.locate.limenPacks()
		local rootPacks = schema.locate.absolute(`{string.gsub(string.gsub(ctx.run.root, "\\", "/"), "/+$", "")}/packs`)
		local dirs = { rootPacks }
		if string.lower(rootPacks) ~= string.lower(own) then
			table.insert(dirs, own)
		end
		for _, packsDir in dirs do
			local found, _, foundOrigin = schema.load.clientLauncher(packsDir, harness.id)
			if found and foundOrigin then
				origin = foundOrigin
				break
			end
		end
	end
	if origin then
		return {
			id = harness.id,
			pack = origin.pack,
			version = origin.version,
			file = origin.file,
			sha256 = origin.sha256,
			source = origin.source,
			commit = origin.commit,
		}
	end
	return { id = harness.id }
end

local function seatSummaries(tools: workflow.Tools, loadedSeats: { schema.LoadedSeat }): { any }?
	local list = {}
	for _, loadedSeat in loadedSeats do
		local topLayer = loadedSeat.pack.layers[#loadedSeat.pack.layers]
		table.insert(list, {
			seat = loadedSeat.key,
			pack = loadedSeat.pack.pack.id,
			version = loadedSeat.pack.pack.version,
			folder = schema.locate.absolute(loadedSeat.dir),
			off = if loadedSeat.seat.off then tools.jsonArray(loadedSeat.seat.off) else nil,
			source = if topLayer then topLayer.source else nil,
			commit = if topLayer then topLayer.commit else nil,
			layers = layersSource(tools, loadedSeat.pack),
		})
	end
	return if #list > 0 then tools.jsonArray(list) else nil
end

local function checksSource(ctx: Ctx, target: schema.Target?, loadedSeats: { schema.LoadedSeat }?): ({ any }, { any }?)
	local tools = ctx.tools
	local limenDir = limenRootFor(ctx)
	local out = {}
	for _, id in ctx.node.checks or {} do
		local found: workflow.Node? = nil
		for _, node in ctx.run.workflow.nodes do
			if node.id == id then
				found = node
				break
			end
		end
		if found and typeof(found.run) == "string" then
			table.insert(out, { id = id, kind = "builtin" })
		elseif found and typeof(found.run) == "table" then
			local scriptFile: string? = nil
			local scriptSha: string? = nil
			for _, part in found.run :: { string } do
				local norm = string.gsub(part, "\\", "/")
				local rel = string.match(norm, "^{limen}/(.+)$")
				if rel then
					local full = `{limenDir}/{rel}`
					if tools.isFile(full) then
						scriptFile = rel
						scriptSha = tools.sha256(tools.readFile(full))
						break
					end
				end
			end
			table.insert(out, { id = id, kind = "workflow", file = scriptFile, sha256 = scriptSha })
		else
			table.insert(out, { id = id, kind = "workflow" })
		end
	end
	local seatsOut: { any }? = nil
	if target and hasCheck(ctx, "commands") then
		for _, item in target.checks or {} do
			table.insert(out, { id = item.id, kind = "target" })
		end
		if loadedSeats and #loadedSeats > 0 then
			seatsOut = seatSummaries(tools, loadedSeats)
			for _, loadedSeat in loadedSeats do
				for _, check in loadedSeat.pack.checks do
					table.insert(out, {
						id = check.id,
						kind = "seated",
						seat = loadedSeat.key,
						pack = check.pack,
						version = check.version,
						file = check.file,
						sha256 = check.sha256,
						source = check.source,
						commit = check.commit,
					})
				end
			end
		end
	elseif loadedSeats and #loadedSeats > 0 then
		local hasGuides = false
		for _, loadedSeat in loadedSeats do
			if #loadedSeat.pack.guides > 0 then
				hasGuides = true
				break
			end
		end
		if hasGuides then
			seatsOut = seatSummaries(tools, loadedSeats)
		end
	end
	return tools.jsonArray(out), seatsOut
end

type SourcesInput = {
	target: schema.Target?,
	targetFile: string?,
	targetSha: string?,
	loaded: schema.LoadedPack?,
	loadedSeats: { schema.LoadedSeat }?,
	roleId: string?,
	policyKinds: { string }?,
	guides: { GuideOriginEntry }?,
	seatedGuidesBytes: number?,
	handoffSchema: { file: string, sha256: string }?,
}

local function sourcesOf(ctx: Ctx, input: SourcesInput): { [string]: any }
	local tools = ctx.tools
	local checksList, seatsList = checksSource(ctx, input.target, input.loadedSeats)
	local out: { [string]: any } = {
		workflow = {
			id = ctx.run.workflow.id,
			version = ctx.run.workflow.version,
		},
		checks = checksList,
	}
	if input.targetFile and input.targetSha then
		out.target = {
			file = schema.locate.normalize(input.targetFile),
			sha256 = input.targetSha,
		}
	end
	if input.loaded then
		out.layers = layersSource(tools, input.loaded)
		out.role = roleSource(tools, input.loaded, input.roleId)
		if input.policyKinds and #input.policyKinds > 0 then
			out.policies = policiesSource(tools, input.loaded, input.policyKinds)
		end
	end
	if seatsList then
		out.seats = seatsList
	end
	if input.guides and #input.guides > 0 then
		local guideList = {}
		for _, entry in input.guides do
			table.insert(guideList, {
				seat = entry.seat,
				id = entry.id,
				pack = entry.pack,
				version = entry.version,
				file = entry.file,
				sha256 = entry.sha256,
				bytes = entry.bytes,
				source = entry.source,
				commit = entry.commit,
			})
		end
		out.guides = tools.jsonArray(guideList)
	end
	if input.seatedGuidesBytes ~= nil then
		out.seatedGuidesBytes = input.seatedGuidesBytes
	end
	if input.handoffSchema then
		out.schema = input.handoffSchema
	end
	out.launcher = launcherSource(ctx, input.loaded)
	return out
end

-- The parts of a packet every node shares.
local function common(ctx: Ctx, at: string): Packet
	return {
		packet = nodes.PACKET,
		run = ctx.run.id,
		node = ctx.node.id,
		attempt = ctx.attempt,
		role = ctx.node.role,
		workspace = at,
		checks = checksOf(ctx),
		feedback = ctx.tools.jsonArray(table.clone(ctx.feedback)),
		show = command(ctx, { "work", "show", ctx.run.dir }),
		done = command(ctx, { "work", "done", ctx.run.dir }),
		noteForbids = launch.ANYTHING,
		files = command(ctx, { "work", "files", ctx.run.dir }),
		told = if ctx.told
			then { by = ctx.told.by, note = ctx.told.note, to = ctx.told.to, from = ctx.told.from }
			else nil,
	}
end

-- Every file the worktree holds uncommitted, with a hash of what it holds,
-- "gone" for one it no longer holds.
local function heldIn(ctx: Ctx, dir: string): { { path: string, sha256: string } }
	local out = {}
	for _, path in planCheck.pending(ctx :: any, dir) do
		local full = `{dir}/{path}`
		table.insert(out, { path = path, sha256 = if ctx.tools.isFile(full) then ctx.tools.sha256(ctx.tools.readFile(full)) else "gone" })
	end
	return out
end

-- What of `held` earlier attempts of this node left, grouped by the attempt
-- that left each file, earliest first; only files `role` may read. Found from
-- the attempt before this one's packet: a file that changed since it opened
-- was left by it, and one that did not was left by whichever attempt that
-- packet said left it. What was there before, as another node's uncommitted
-- work, was left by none of them, and what another node committed is not
-- held at all. A packet from before packets held this says only that an
-- earlier attempt left each file, attempt 0.
local function inheritedOf(
	ctx: Ctx,
	held: { { path: string, sha256: string } },
	role: schema.Role,
	targetId: string,
	roles: { schema.Role }
): { { attempt: number, files: { string } } }
	local file = `{ctx.run.dir}/packets/{ctx.node.id}-{ctx.attempt - 1}.json`
	if ctx.attempt <= 1 or #held == 0 or not ctx.tools.isFile(file) then
		return {}
	end
	local before = ctx.tools.jsonDecode(ctx.tools.readFile(file)) :: any
	local was: { [string]: string }, from: { [string]: number } = {}, {}
	for _, entry in if typeof(before.held) == "table" then before.held else {} do
		was[entry.path] = entry.sha256
	end
	for _, group in if typeof(before.inherited) == "table" then before.inherited else {} do
		for _, path in group.files do
			from[path] = group.attempt
		end
	end
	local paths = {}
	for _, entry in held do
		table.insert(paths, entry.path)
	end
	local readable = {}
	for _, path in scope.reads(role, targetId, paths, roles) or {} do
		readable[path] = true
	end
	local byAttempt: { [number]: { string } } = {}
	for _, entry in held do
		local attempt: number? = nil
		if typeof(before.held) ~= "table" then
			attempt = 0
		elseif was[entry.path] ~= entry.sha256 then
			attempt = ctx.attempt - 1
		else
			attempt = from[entry.path]
		end
		if attempt and readable[entry.path] then
			byAttempt[attempt] = byAttempt[attempt] or {}
			table.insert(byAttempt[attempt], entry.path)
		end
	end
	local attempts: { number } = {}
	for attempt in byAttempt do
		table.insert(attempts, attempt)
	end
	table.sort(attempts)
	local out: { { attempt: number, files: { string } } } = {}
	for _, attempt in attempts do
		local files = byAttempt[attempt]
		table.sort(files)
		table.insert(out, { attempt = attempt, files = ctx.tools.jsonArray(files) })
	end
	return out
end

-- `folder` as a path relative to the workspace at `at`, "" for all of it; nil
-- and why when it leads outside.
local function within(at: string, folder: string?): (string?, string?)
	if folder == nil then
		return "", nil
	end
	local path = string.gsub(folder, "\\", "/") :: string
	local root = string.gsub(string.gsub(at, "\\", "/"), "/+$", "") :: string
	if string.match(path, "^%a:") or string.match(path, "^/") then
		local lowered, prefix = string.lower(path), string.lower(root)
		if lowered == prefix then
			path = ""
		elseif string.sub(lowered, 1, #prefix + 1) == prefix .. "/" then
			path = string.sub(path, #prefix + 2)
		else
			return nil, `{folder} is outside your workspace, {at}`
		end
	end
	local parts = {}
	for part in string.gmatch(path, "[^/]+") do
		if part == ".." then
			return nil, `{folder} leads out of your workspace; give a folder inside it`
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return table.concat(parts, "/"), nil
end

-- Files inside `given` setup outputs under `dir` that `reads` name by literal
-- leading path and match as globs, minus `forbids`, bypassing ownership.
local function outputFiles(
	tools: workflow.Tools,
	dir: string,
	given: { string },
	reads: { string },
	forbids: { string }
): { string }
	local compiledForbids = glob.compileAll(forbids)
	local out: { string } = {}
	local seen: { [string]: boolean } = {}
	local function add(rel: string, reaching: { glob.Glob })
		if not seen[rel] and glob.matchesAny(reaching, rel) and not glob.matchesAny(compiledForbids, rel) then
			seen[rel] = true
			table.insert(out, rel)
		end
	end
	local function walk(at: string, prefix: string, reaching: { glob.Glob })
		for _, name in tools.listDir(at) do
			local full = `{at}/{name}`
			if tools.isDir(full) then
				walk(full, `{prefix}{name}/`, reaching)
			elseif tools.isFile(full) then
				add(`{prefix}{name}`, reaching)
			end
		end
	end
	for _, output in given do
		local reaching: { glob.Glob } = {}
		for _, pattern in reads do
			if glob.reaches(pattern, output) then
				table.insert(reaching, glob.compile(pattern))
			end
		end
		if #reaching == 0 then
			continue
		end
		local clean = (string.gsub(output, "/$", ""))
		if clean == "" then
			continue
		end
		local full = `{dir}/{clean}`
		if tools.isDir(full) then
			walk(full, `{clean}/`, reaching)
		elseif tools.isFile(full) then
			add(clean, reaching)
		end
	end
	table.sort(out)
	return out
end

-- Every file under `dir`, by its path below it, but the folder limen keeps, a
-- silo's own repository, and any setup `outputs` a silo was given.
local function present(tools: workflow.Tools, dir: string, given: { string }?): { string }
	local out = {}
	local outputs: { string } = given or {}
	local function walk(at: string, prefix: string)
		for _, name in tools.listDir(at) do
			local path = `{at}/{name}`
			local isDir = tools.isDir(path)
			local relative = `{prefix}{name}{if isDir then "/" else ""}`
			if prefix == "" and (name == OWN_ROOT or name == silo.REPOSITORY) then
				continue
			elseif silo.inside(outputs, relative) or silo.inside(outputs, `{prefix}{name}`) then
				continue
			elseif isDir then
				walk(path, `{prefix}{name}/`)
			elseif tools.isFile(path) then
				table.insert(out, `{prefix}{name}`)
			end
		end
	end
	if tools.isDir(dir) then
		walk(dir, "")
	end
	table.sort(out)
	return out
end

-- The paths of `paths` under `under`, "" for all.
local function under(paths: { string }, folder: string): { string }
	if folder == "" then
		return paths
	end
	local out = {}
	for _, path in paths do
		if path == folder or string.sub(path, 1, #folder + 1) == folder .. "/" then
			table.insert(out, path)
		end
	end
	return out
end

local function ensureOwn(ctx: Ctx, dir: string)
	workspace.makeDirs(ctx.tools, `{dir}/{OWN}`)
	ctx.tools.writeFile(`{dir}/{OWN_ROOT}/.gitignore`, "*\n")
	-- A client's word that it is done, from an earlier attempt, is not this one's.
	if ctx.tools.isFile(`{dir}/{OWN}/done.json`) then
		ctx.tools.removeFile(`{dir}/{OWN}/done.json`)
	end
end

local session = {}

function session.open(ctx: Ctx): Opened
	local state, node, tools = ctx.state, ctx.node, ctx.tools
	local target, targetId, targetFile, targetProblem, targetSha = targetOf(ctx)
	if targetProblem then
		return { ok = false, summary = targetProblem }
	end
	local worktree = worktreeOf(ctx, target)
	if typeof(worktree) ~= "table" or not target or not targetFile then
		return { ok = false, summary = "no worktree: a worktree node runs before a session" }
	end
	-- A check of this node reads the worktree from the state it is given.
	state.worktree = worktree
	local brief = state.brief
	local received = next(ctx.handoffs) ~= nil
	if not received and (typeof(brief) ~= "table" or typeof(brief.task) ~= "string") then
		return { ok = false, summary = "no task: state.brief.task says what the session is to do" }
	end
	if not node.budget then
		return { ok = false, summary = `{node.id} has no budget, and a session never runs without one` }
	end
	local active, activeProblem = activePacksOf(ctx, target, targetFile)
	if not active then
		return { ok = false, summary = activeProblem :: string }
	end
	local loaded, loadedSeats = active.pack, active.seats
	local role = roleOf(loaded, node.role)
	if not role then
		return { ok = false, summary = `pack {loaded.pack.id} has no role {tostring(node.role)}` }
	end
	local guides, guideOrigins, guidesProblem = guidesOf(ctx, loaded, role)
	if not guides then
		return { ok = false, summary = guidesProblem :: string }
	end
	local packGuides, packGuideOrigins, seatedGuides, seatedGuideOrigins, seatedGuidesBytes =
		packAndSeatedGuidesOf(loaded, loadedSeats, guideOrigins)
	local allGuideOrigins: { GuideOriginEntry } = {}
	for _, origin in guideOrigins :: { schema.FileOrigin } do
		table.insert(allGuideOrigins, {
			pack = origin.pack,
			version = origin.version,
			file = origin.file,
			sha256 = origin.sha256,
			source = origin.source,
			commit = origin.commit,
		})
	end
	for _, origin in packGuideOrigins do
		table.insert(allGuideOrigins, origin)
	end
	for _, origin in seatedGuideOrigins do
		table.insert(allGuideOrigins, origin)
	end
	local base, baseProblem = silo.plan(tools :: any, target, role, loaded.roles, worktree.dir)
	if not base then
		return { ok = false, summary = baseProblem :: string }
	end
	local plan = base
	if base.siloed then
		local current, planProblem = silo.plan(tools :: any, target, role, loaded.roles, worktree.dir, silo.current(tools :: any, worktree.dir))
		if not current then
			return { ok = false, summary = planProblem :: string }
		end
		plan = current
	end
	local readable = plan.readable
	local profile = if node.profile == "read" then "read" else "write"

	-- A role that may read every file of the worktree works in it; any other
	-- works where only what it may read exists, with what its commands need.
	local siloed = base.siloed
	local at = worktree.dir
	if siloed then
		local fresh, why = freshDir(ctx, "workspaces")
		if not fresh then
			return { ok = false, summary = why :: string }
		end
		at = fresh
		local given, buildProblem = silo.build(tools :: any, plan, worktree.dir, at, outputsOf(ctx))
		if not given then
			return { ok = false, summary = buildProblem :: string }
		end
		local upward, configs = upwardOf(ctx, loaded)
		-- The silo's own repository is there by design; one above it is not.
		local hazards = workspace.hazards(tools, at, upward, configs, true)
		if #hazards > 0 then
			local named = {}
			for _, hazard in hazards do
				table.insert(named, `{hazard.path} ({hazard.what})`)
			end
			return { ok = false, summary = `the workspace is not clean: {table.concat(named, "; ")}` }
		end
	end
	ensureOwn(ctx, at)

	-- Every handoff this node receives, as a file in its workspace.
	local senders = {}
	for sender in ctx.handoffs do
		table.insert(senders, sender)
	end
	table.sort(senders)
	local handoffs = {}
	if #senders > 0 then
		workspace.makeDirs(tools, `{at}/{OWN}/handoffs`)
		for _, sender in senders do
			local text = tools.jsonEncode(clearance.forReceiver(ctx.handoffs[sender]))
			tools.writeFile(`{at}/{OWN}/handoffs/{sender}.json`, text .. "\n")
			table.insert(handoffs, { from = sender, file = `{OWN}/handoffs/{sender}.json`, value = text })
		end
	end

	local sections = {}
	local title: string? = nil
	if typeof(brief) == "table" and not received then
		title = brief.title
		for _, heading in { "Read", "Scope", "Deferred", "Traps", "Done when", "Flag" } do
			local text = brief.sections and brief.sections[heading]
			if typeof(text) == "string" then
				table.insert(sections, { heading = heading, text = text })
			end
		end
		if #sections == 0 then
			table.insert(sections, { heading = "Task", text = brief.task })
		end
	end
	local commands = {}
	for _, allowed in if typeof(brief) == "table" and not received then brief.allow or {} else {} do
		table.insert(commands, allowed)
	end

	local packet = common(ctx, at)
	packet.profile = profile
	packet.label = role.label
	packet.siloed = siloed
	packet.branch = if siloed then nil else worktree.branch
	packet.title = title
	packet.sections = tools.jsonArray(sections)
	packet.task = if received then nodes.RECEIVED else nil
	packet.guides = if #guides > 0 then tools.jsonArray(guides) else nil
	packet.packGuides = if #packGuides > 0 then tools.jsonArray(packGuides) else nil
	packet.seatedGuides = if #seatedGuides > 0 then tools.jsonArray(seatedGuides) else nil
	packet.handoffs = tools.jsonArray(handoffs)
	packet.commands = tools.jsonArray(commands)
	packet.notes = tools.jsonArray(notesOn(ctx, target, worktree.checkout, readable, worktree.dir))
	packet.notesFor = command(ctx, { "notes", "for", targetFile, "<path>", "--checkout", at })
	packet.plan = if profile == "write" then `{at}/{PLAN}` else nil
	packet.remove = if profile == "write" then command(ctx, { "work", "remove", ctx.run.dir }) else nil
	if profile == "write" then
		-- The policy the plan check will apply, as every layer composes it.
		local policy = loaded.policies.commits
		local usable = if policy and #commitRules.validate(policy) == 0 then policy else nil
		-- A session given the brief answers its flags in the plan.
		local flags = if typeof(brief) == "table" and not received and typeof(brief.sections) == "table" then briefs.flags(brief.sections.Flag) else nil
		packet.committing = tools.jsonArray(planCheck.instructions(usable, `{at}/{PLAN}`, flags))
	end
	packet.env = worktree.env
	-- What earlier attempts of the node left uncommitted, which this one
	-- inherits; and what the worktree holds now, for the next attempt to tell
	-- what this one leaves.
	local held = heldIn(ctx, worktree.dir)
	local inherited = inheritedOf(ctx, held, role, targetId :: string, loaded.roles)
	packet.inherited = if #inherited > 0 then tools.jsonArray(inherited) else nil
	packet.held = tools.jsonArray(held)
	-- What earlier visits of the node committed, still on the branch.
	local onBranch = {}
	for _, made in ctx.committed or {} do
		local ancestor = tools.run("git", { "-C", worktree.dir, "merge-base", "--is-ancestor", made.sha, "HEAD" })
		if ancestor.ok then
			table.insert(onBranch, { sha = made.sha, subject = made.subject })
		end
	end
	packet.committed = if #onBranch > 0 then tools.jsonArray(onBranch) else nil
	-- What close needs, which the packet does not show.
	packet.owns = tools.jsonArray(role.owns[target.id] or {})
	packet.materialized = if siloed then tools.jsonArray(readable) else nil
	packet.head = if siloed then nil else git(ctx, worktree.dir, { "rev-parse", "HEAD" })
	local policyKinds: { string } = {}
	if profile == "write" then
		table.insert(policyKinds, "commits")
	end
	if hasCheck(ctx, "comments") then
		table.insert(policyKinds, "comments")
	end
	packet.sources = sourcesOf(ctx, {
		target = target,
		targetFile = targetFile,
		targetSha = targetSha,
		loaded = loaded,
		loadedSeats = loadedSeats,
		roleId = role.id,
		policyKinds = policyKinds,
		guides = allGuideOrigins,
		seatedGuidesBytes = if #seatedGuides > 0 then seatedGuidesBytes else nil,
	})
	return { ok = true, packet = packet, workspace = at }
end

local function owned(globs: { string }, path: string): boolean
	for _, glob in globs do
		if scope.glob.match(glob, path) then
			return true
		end
	end
	return false
end

-- Which of `paths` the worktree's git ignores, as a set.
local function ignoredIn(tools: workflow.Tools, dir: string, paths: { string }): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if #paths == 0 then
		return out
	end
	local batch: { string } = {}
	local bytes = 0
	local function flush()
		if #batch == 0 then
			return
		end
		local args = { "-C", dir, "-c", "core.quotePath=false", "check-ignore", "--" }
		table.move(batch, 1, #batch, #args + 1, args)
		local result = tools.run("git", args)
		if result.code == 0 and result.stdout ~= "" then
			for _, matched in lines(result.stdout) do
				out[matched] = true
			end
		end
		table.clear(batch)
		bytes = 0
	end
	for _, path in paths do
		if #batch > 0 and bytes + #path + 1 > 16000 then
			flush()
		end
		table.insert(batch, path)
		bytes += #path + 1
	end
	flush()
	return out
end

-- A materialized workspace's changes copied back into the worktree: every
-- file the client added, changed or removed, if the role owns it. The commit
-- plan goes with them. New files the worktree's git ignores stay behind,
-- named; what the role does not own stays behind, named, and so does any
-- change to an environment file the workspace was given read only.
-- What setup made is neither copied back nor judged, and nor is the silo's
-- own repository: a commit or reset there reaches the worktree only as the
-- files it leaves. Environment files and setup outputs are found again
-- from the target and the run, not from the packet, which never names them.
local function copyBack(ctx: Ctx, packet: Packet, worktree: any, target: schema.Target): ({ string }, { string }, { string }, { string })
	local tools = ctx.tools
	local at = packet.workspace
	local had: { [string]: boolean } = {}
	for _, path in packet.materialized or {} do
		had[path] = true
	end
	local environment: { [string]: boolean } = {}
	for _, path in silo.environmentOf(tools :: any, target, worktree.dir, packet.materialized or {}) do
		environment[path] = true
	end
	local provided = silo.provided(outputsOf(ctx), packet.materialized or {})
	local listed = workspace.list(tools, at)
	local added: { string } = {}
	for _, path in listed do
		if
			not environment[path]
			and not had[path]
			and string.sub(path, 1, #OWN_ROOT + 1) ~= `{OWN_ROOT}/`
			and string.sub(path, 1, #silo.REPOSITORY + 1) ~= `{silo.REPOSITORY}/`
			and not silo.inside(provided, path)
		then
			table.insert(added, path)
		end
	end
	local skipped = ignoredIn(tools, worktree.dir, added)
	local now: { [string]: boolean } = {}
	local copied, refused, readOnly, ignored = {}, {}, {}, {}
	for _, path in listed do
		if environment[path] then
			now[path] = true
			if tools.readFile(`{at}/{path}`) ~= tools.readFile(`{worktree.dir}/{path}`) then
				table.insert(readOnly, path)
			end
		elseif string.sub(path, 1, #OWN_ROOT + 1) ~= `{OWN_ROOT}/` and string.sub(path, 1, #silo.REPOSITORY + 1) ~= `{silo.REPOSITORY}/` and not silo.inside(provided, path) then
			now[path] = true
			if skipped[path] then
				table.insert(ignored, path)
			else
				local text = tools.readFile(`{at}/{path}`)
				local dest = `{worktree.dir}/{path}`
				local same = had[path] and tools.isFile(dest) and tools.readFile(dest) == text
				if not same then
					if owned(packet.owns, path) then
						workspace.makeDirs(tools, string.match(dest, "^(.*)/[^/]+$") :: string)
						tools.writeFile(dest, text)
						table.insert(copied, path)
					else
						table.insert(refused, path)
					end
				end
			end
		end
	end
	for path in environment do
		if not now[path] then
			table.insert(readOnly, path)
		end
	end
	for path in had do
		if not now[path] then
			if owned(packet.owns, path) then
				if tools.isFile(`{worktree.dir}/{path}`) then
					tools.removeFile(`{worktree.dir}/{path}`)
				end
				table.insert(copied, path)
			else
				table.insert(refused, path)
			end
		end
	end
	local plan = `{at}/{PLAN}`
	workspace.makeDirs(tools, `{worktree.dir}/{OWN}`)
	tools.writeFile(`{worktree.dir}/{OWN_ROOT}/.gitignore`, "*\n")
	if tools.isFile(`{worktree.dir}/{PLAN}`) then
		tools.removeFile(`{worktree.dir}/{PLAN}`)
	end
	if tools.isFile(plan) then
		tools.writeFile(`{worktree.dir}/{PLAN}`, tools.readFile(plan))
	end
	table.sort(copied)
	table.sort(refused)
	table.sort(readOnly)
	table.sort(ignored)
	return copied, refused, readOnly, ignored
end

function session.close(ctx: Ctx, _closing: workflow.Closing, packet: Packet): Result
	local target, _, _, targetProblem = targetOf(ctx)
	if targetProblem then
		return fail(targetProblem)
	end
	local worktree = worktreeOf(ctx, target)
	if typeof(worktree) ~= "table" or not target then
		return fail("no worktree: the session's worktree is gone")
	end
	ctx.state.worktree = worktree
	local details: { [string]: any } = {}
	if packet.profile == "write" and packet.siloed then
		local copied, refused, readOnly, ignored = copyBack(ctx, packet, worktree, target :: schema.Target)
		details.copied = ctx.tools.jsonArray(copied)
		if #ignored > 0 then
			details.ignored = ignored
		end
		if #refused > 0 or #readOnly > 0 then
			local said, feedback = {}, {}
			if #refused > 0 then
				details.refused = refused
				table.insert(said, `{#refused} file(s) changed in the workspace that {packet.role} does not own: {table.concat(refused, ", ")}`)
				table.insert(feedback, `You changed {table.concat(refused, ", ")}, which you do not own. Change only the files you own.`)
			end
			if #readOnly > 0 then
				details.readOnly = readOnly
				table.insert(said, `{#readOnly} environment file(s) changed, which the workspace has read only: {table.concat(readOnly, ", ")}`)
				table.insert(feedback, `You changed {table.concat(readOnly, ", ")}, which the commands need and no one may change here. Leave it as it was.`)
			end
			return {
				ok = false,
				summary = `{table.concat(said, "; ")}; so nothing of them was copied back`,
				details = details,
				feedback = feedback,
			}
		end
	elseif packet.profile == "write" then
		-- Only the system commits: a commit the client made is undone, and what
		-- it changed is left for the checks and the commit plan.
		local branch = git(ctx, worktree.dir, { "symbolic-ref", "--quiet", "--short", "HEAD" })
		if branch ~= worktree.branch then
			return fail(`the worktree is on {branch or "no branch"}, not {worktree.branch}: the client switched it`, { `Stay on the branch {worktree.branch}.` })
		end
		local head = git(ctx, worktree.dir, { "rev-parse", "HEAD" })
		if head ~= packet.head then
			local undone = #lines(git(ctx, worktree.dir, { "rev-list", `{packet.head}..HEAD` }) or "")
			local _, problem = git(ctx, worktree.dir, { "reset", "--quiet", packet.head })
			if problem then
				return fail(`the client committed, and its commits could not be undone: {problem}`)
			end
			details.undone = undone
		end
	end
	local pending = planCheck.pending(ctx :: any, worktree.dir)
	details.pending = ctx.tools.jsonArray(pending)
	if packet.profile == "write" then
		local brief = ctx.state.brief
		local received = next(ctx.handoffs) ~= nil
		local asked = if typeof(brief) == "table" and not received and typeof(brief.sections) == "table"
			then briefs.flags(brief.sections.Flag)
			else {}
		if #asked > 0 then
			local planFile = `{worktree.dir}/{PLAN}`
			local body: { [string]: any } = {}
			if ctx.tools.isFile(planFile) then
				local ok, decoded = pcall(ctx.tools.jsonDecode, ctx.tools.readFile(planFile))
				if ok and typeof(decoded) == "table" then
					body = decoded :: { [string]: any }
				end
			end
			details.flags = planCheck.answers(body, asked)
		end
	end
	local summary = if #pending == 0 and ctx.node.allowNoChange == true
		then "changed nothing"
		else `closed with {#pending} changed file(s) in the worktree`
	return { ok = true, summary = summary, details = details }
end

-- What the session's worktree holds: the commit it stands on, each file git
-- shows as changed or new, and a hash of what git shows of each, its diff and
-- every new file's contents. The run's own folder is left out.
function session.fingerprint(ctx: Ctx): workflow.Fingerprint?
	local worktree = worktreeOf(ctx, targetOf(ctx))
	if typeof(worktree) ~= "table" or not ctx.tools.isDir(worktree.dir) then
		return nil
	end
	local head = git(ctx, worktree.dir, { "rev-parse", "HEAD" })
	-- Hashed as git prints it, so a fingerprint taken before paths were read
	-- with -z still matches; the paths themselves come from planCheck.status.
	local status = git(ctx, worktree.dir, { "status", "--porcelain=v1", "--untracked-files=all", "--", ".", `:(exclude){OWN_ROOT}` }) or ""
	local diff = git(ctx, worktree.dir, { "diff", "--binary", "HEAD", "--", ".", `:(exclude){OWN_ROOT}` }) or ""
	local files, untracked = {}, {}
	for _, entry in planCheck.status(ctx, worktree.dir, { "--untracked-files=all", "--", ".", `:(exclude){OWN_ROOT}` }) or {} do
		table.insert(files, entry.path)
		if entry.code == "??" then
			table.insert(untracked, entry.path)
		end
	end
	table.sort(files)
	table.sort(untracked)
	local parts = { status, diff }
	for _, path in untracked do
		local full = `{worktree.dir}/{path}`
		table.insert(parts, `{path}\0{if ctx.tools.isFile(full) then ctx.tools.sha256(ctx.tools.readFile(full)) else "missing"}`)
	end
	return { head = head, files = files, sha256 = ctx.tools.sha256(table.concat(parts, "\n")) }
end

-- Every file the attempt's role may read in its workspace, under `folder`:
-- non-output files through scope.reads, plus files inside given setup outputs
-- named literally and matched by the role's reads, minus its forbids.
function session.files(ctx: Ctx, packet: Packet, folder: string?): ({ string }?, string?)
	local at = packet.workspace :: string
	local wanted, outside = within(at, folder)
	if not wanted then
		return nil, outside
	end
	local target, _, targetFile, targetProblem = targetOf(ctx)
	if targetProblem then
		return nil, targetProblem
	end
	if not target or not targetFile then
		return nil, "the run names no target, so what its roles may read cannot be told"
	end
	local loaded, problem = packOf(ctx, target, targetFile)
	if not loaded then
		return nil, problem
	end
	local role = roleOf(loaded, packet.role)
	if not role then
		return nil, `pack {loaded.pack.id} has no role {tostring(packet.role)}`
	end
	local here: { string }
	local provided: { string } = {}
	if packet.siloed then
		provided = silo.provided(outputsOf(ctx), packet.materialized or {})
		here = present(ctx.tools, at, provided)
	else
		-- A worktree: what git tracks, and what it would, but not what it ignores.
		here = {}
		for _, path in lines(git(ctx, at, { "ls-files", "--cached", "--others", "--exclude-standard", "--", ".", `:(exclude){OWN_ROOT}` }) or "") do
			if ctx.tools.isFile(`{at}/{path}`) then
				table.insert(here, path)
			end
		end
		table.sort(here)
	end
	local readable, issues = scope.reads(role, target.id, here, loaded.roles)
	if not readable then
		return nil, `{role.id}'s reads in {target.id}: {table.concat(issues, "; ")}`
	end
	if packet.siloed and #provided > 0 then
		local extra = outputFiles(
			ctx.tools,
			at,
			provided,
			role.reads.targets[target.id] or {},
			role.forbids.paths[target.id] or {}
		)
		if #extra > 0 then
			local merged = table.clone(readable)
			local seen: { [string]: boolean } = {}
			for _, path in merged do
				seen[path] = true
			end
			for _, path in extra do
				if not seen[path] then
					seen[path] = true
					table.insert(merged, path)
				end
			end
			table.sort(merged)
			readable = merged
		end
	end
	return under(readable, wanted :: string), nil
end

-- What a record made before fingerprints were taken says the worktree held
-- when its last attempt closed: the files the attempt's checks found changed.
function session.recorded(record: workflow.NodeRecord): workflow.Fingerprint?
	local files: { string }? = nil
	for _, check in record.checks or {} do
		local changed = if typeof(check.details) == "table" then (check.details :: any).changed else nil
		if check.attempt == record.attempts and typeof(changed) == "table" then
			files = {}
			for _, path in changed do
				table.insert(files :: { string }, tostring(path))
			end
		end
	end
	if not files then
		return nil
	end
	table.sort(files :: { string })
	return { files = files :: { string } }
end

-- The fields a handoff's schema asks for, one line each.
local function describe(shape: { [string]: any }): { string }
	local out = {}
	local names = {}
	for name in shape.properties or {} do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local field = shape.properties[name]
		local kind = field.type or "value"
		if kind == "array" and field.items then
			local item = field.items
			if item.type == "object" and item.properties then
				local inner = {}
				for key in item.properties do
					table.insert(inner, key)
				end
				table.sort(inner)
				kind = `a list of objects with {table.concat(inner, ", ")}`
			else
				kind = `a list of {item.type or "value"}s`
			end
		end
		local limit = if field.maxLength then `, at most {field.maxLength} characters` else ""
		local required = if table.find(shape.required or {}, name) then ", required" else ""
		table.insert(out, `- {name}: {kind}{limit}{required}`)
	end
	return out
end

-- What each kind of input is called in a session's folder, and how the
-- session is told of it.
local GIVEN: { [string]: { path: string, says: string } } = {
	brief = { path = "brief.md", says = "the brief the change was made from" },
	diff = { path = "diff.patch", says = "the diff of what changed" },
	transcripts = { path = "transcripts/", says = "the transcripts of the run's earlier sessions" },
}

-- The node's declared inputs, written into `folder` and kept in the run
-- directory as `inputs/<node>-<attempt>/`, so what the session saw is part of
-- the run and a gate can check what it hands on against exactly that. Returns
-- a line per input for the packet, or nil and why.
function nodes.gather(ctx: Ctx, folder: string): ({ string }?, string?)
	local state, node, tools, run = ctx.state, ctx.node, ctx.tools, ctx.run
	local worktree, brief = state.worktree, state.brief
	local kept = `{run.dir}/inputs/{node.id}-{ctx.attempt}`
	local why = taken(ctx, kept)
	if why then
		return nil, why
	end
	local files: { string } = {}
	local function put(path: string, text: string)
		for _, dir in { folder, kept } do
			workspace.makeDirs(tools, string.match(`{dir}/{path}`, "^(.*)/[^/]+$") :: string)
			tools.writeFile(`{dir}/{path}`, text)
		end
		table.insert(files, path)
	end
	local said: { string } = {}
	local tracked: { string }? = nil
	for _, input in node.inputs or {} do
		if input == "brief" then
			put(GIVEN.brief.path, brief.text or brief.task or "")
		elseif input == "diff" then
			local diff = tools.run("git", { "-C", worktree.dir, "diff", worktree.commit, "HEAD" })
			if not diff.ok then
				return nil, `no diff since the base: {diff.stderr}`
			end
			put(GIVEN.diff.path, diff.stdout)
		elseif input == "transcripts" then
			for _, session in state.sessions or {} do
				if session.node ~= node.id and typeof(session.transcript) == "string" then
					local file = join(run.dir, session.transcript)
					if tools.isFile(file) then
						-- By the transcript's own name, which no other session shares.
						local name = string.match(session.transcript, "([^/\\]+)$") or `{session.node}-{session.attempt}.txt`
						put(`transcripts/{name}`, tools.readFile(file))
					end
				end
			end
		else
			if not tracked then
				tracked = lines(git(ctx, worktree.dir, { "ls-files" }) or "")
			end
			for _, path in tracked :: { string } do
				if scope.glob.match(input, path) then
					put(`files/{path}`, tools.readFile(`{worktree.dir}/{path}`))
				end
			end
		end
		local known = GIVEN[input]
		table.insert(said, if known then `- {known.path}: {known.says}` else `- files/: the files matching {input}`)
	end
	state.seen = state.seen or {}
	state.seen[node.id] = { inputs = node.inputs, dir = kept, files = files }
	return said, nil
end

local handoff = {}

-- A handoff from what the run's work changed: a folder holding only the
-- node's declared `inputs`, such as the diff since the base and the brief,
-- and a packet asking for one JSON object in a file there, which the engine
-- checks against the node's handoff schema.
function handoff.open(ctx: Ctx): Opened
	local state, node, tools, run = ctx.state, ctx.node, ctx.tools, ctx.run
	if typeof(state.worktree) ~= "table" or typeof(state.brief) ~= "table" then
		return { ok = false, summary = "no worktree or brief: a handoff condenses a run's work" }
	end
	if not node.handoff or not node.budget then
		return { ok = false, summary = `{node.id} declares no handoff or no budget` }
	end
	if not node.inputs then
		return { ok = false, summary = `{node.id} declares no inputs, so what it hands on cannot be cleared against what it saw` }
	end
	local fresh, why = freshDir(ctx, "handoff")
	if not fresh then
		return { ok = false, summary = why :: string }
	end
	local folder = fresh :: string
	workspace.makeDirs(tools, folder)
	local given, problem = nodes.gather(ctx, folder)
	if not given then
		return { ok = false, summary = problem :: string }
	end
	ensureOwn(ctx, folder)
	local schemaRel = `schemas/handoffs/{node.handoff.schema}.json`
	local schemaFile = `{run.root}/{schemaRel}`
	local schemaBytes = tools.readFile(schemaFile)
	local schemaSha = tools.sha256(schemaBytes)
	local shape = tools.jsonDecode(schemaBytes) :: any
	local glossaryFile = `{run.root}/schemas/glossary.json`
	local glossary = if tools.isFile(glossaryFile) then tools.jsonDecode(tools.readFile(glossaryFile)) :: { [string]: any } else nil
	local schemaErrors = schema.checker.validateSchema(shape, {
		glossary = glossary,
		schemaRoot = schemaRel,
	})
	if #schemaErrors > 0 then
		return { ok = false, summary = `the {node.handoff.schema} handoff schema is invalid: {schemaErrors[1]}` }
	end
	local target, _, targetFile, targetProblem, targetSha = targetOf(ctx)
	local loaded: schema.LoadedPack? = nil
	local loadedSeats: { schema.LoadedSeat } = {}
	if target and targetFile and not targetProblem then
		if target.seats and next(target.seats) ~= nil then
			local active, activeProblem = activePacksOf(ctx, target, targetFile)
			if not active then
				return { ok = false, summary = activeProblem :: string }
			end
			loaded = active.pack
			loadedSeats = active.seats
		else
			loaded = packOf(ctx, target, targetFile)
		end
	else
		local seats, seatsProblem = seatsOf(ctx, target, targetFile)
		if not seats then
			return { ok = false, summary = seatsProblem :: string }
		end
		loadedSeats = seats
	end
	local packGuides, packGuideOrigins, seatedGuides, seatedGuideOrigins, seatedGuidesBytes =
		packAndSeatedGuidesOf(loaded, loadedSeats, nil)
	local allGuideOrigins: { GuideOriginEntry } = {}
	for _, origin in packGuideOrigins do
		table.insert(allGuideOrigins, origin)
	end
	for _, origin in seatedGuideOrigins do
		table.insert(allGuideOrigins, origin)
	end
	local packet = common(ctx, folder)
	packet.profile = "read"
	packet.inputs = tools.jsonArray(given)
	packet.packGuides = if #packGuides > 0 then tools.jsonArray(packGuides) else nil
	packet.seatedGuides = if #seatedGuides > 0 then tools.jsonArray(seatedGuides) else nil
	local decisionsProp = shape.properties and shape.properties.decisions
	local decisionProps = decisionsProp and decisionsProp.items and decisionsProp.items.properties
	local hasAnchors = decisionProps ~= nil and decisionProps.anchors ~= nil
	packet.handoff = {
		file = `{folder}/{HANDOFF}`,
		schema = node.handoff.schema,
		to = node.handoff.to,
		description = shape.description or "what the change does",
		fields = tools.jsonArray(describe(shape)),
		schemaFile = schemaFile,
		clearance = if hasCheck(ctx, "clearance") then clearance.RUN else false,
		anchors = if hasAnchors then true else nil,
	}
	packet.sources = sourcesOf(ctx, {
		target = target,
		targetFile = targetFile,
		targetSha = targetSha,
		loaded = loaded,
		loadedSeats = loadedSeats,
		roleId = node.role,
		guides = if #allGuideOrigins > 0 then allGuideOrigins else nil,
		seatedGuidesBytes = if #seatedGuides > 0 then seatedGuidesBytes else nil,
		handoffSchema = { file = schemaRel, sha256 = schemaSha },
	})
	return { ok = true, packet = packet, workspace = folder }
end

-- A handoff that is missing, not JSON, or breaks its schema is refused
-- before the node closes, each issue naming the field.
function handoff.ready(tools: workflow.Tools, packet: Packet): { string }
	local file = packet.handoff.file
	if not tools.isFile(file) then
		return { `nothing was written to {file}` }
	end
	local ok, value = pcall(tools.jsonDecode, tools.readFile(file))
	if not ok or typeof(value) ~= "table" then
		return { `{file} does not hold one JSON object` }
	end
	local schemaFile = packet.handoff.schemaFile :: string
	local shape = tools.jsonDecode(tools.readFile(schemaFile)) :: any
	local schemasDir = string.match(string.gsub(schemaFile, "\\", "/"), "^(.-/schemas)/")
	local glossaryFile = if schemasDir then `{schemasDir}/glossary.json` else nil
	local glossary = if glossaryFile and tools.isFile(glossaryFile) then tools.jsonDecode(tools.readFile(glossaryFile)) :: { [string]: any } else nil
	local issues, schemaErrors = schema.checker.check(shape, value, {
		root = "handoff",
		glossary = glossary,
		schemaRoot = `schemas/handoffs/{packet.handoff.schema}.json`,
	})
	if #schemaErrors > 0 then
		return schemaErrors
	end
	return issues :: { string }
end

function handoff.close(ctx: Ctx, _closing: workflow.Closing, packet: Packet): Result
	local file = packet.handoff.file
	if not ctx.tools.isFile(file) then
		return fail(`no handoff: nothing was written to {file}`, { `Write the handoff, one JSON object, to {file}.` })
	end
	local ok, value = pcall(ctx.tools.jsonDecode, ctx.tools.readFile(file))
	if not ok or typeof(value) ~= "table" then
		return fail(`the handoff in {file} is not one JSON object`, { `Write the handoff to {file} as one JSON object and nothing else.` })
	end
	return { ok = true, summary = `a {packet.handoff.schema} handoff`, handoff = value }
end

-- What a handoff node may read: all its folder holds of what it was given.
function handoff.files(ctx: Ctx, packet: Packet, folder: string?): ({ string }?, string?)
	local at = packet.workspace :: string
	local wanted, outside = within(at, folder)
	if not wanted then
		return nil, outside
	end
	return under(present(ctx.tools, at), wanted :: string), nil
end

local function joinOr(items: { string }): string
	if #items <= 1 then
		return items[1] or ""
	end
	return `{table.concat(items, ", ", 1, #items - 1)} or {items[#items]}`
end

-- A packet as text for an agent to read: plain Markdown, from its data alone.
function nodes.render(packet: Packet): string
	local out: { string } = {}
	local function add(...: string)
		for _, line in { ... } do
			table.insert(out, line)
		end
	end
	local role = if packet.role then `the {packet.role}` else "its author"
	add(`# {packet.title or packet.node}`, "")
	add(`You are working as {role} on the node {packet.node}, attempt {packet.attempt}, of the run {packet.run}.`, "")
	add(`Workspace: {packet.workspace}`, "")
	if packet.handoff then
		add("Work only in this directory. It holds what you are given of the change, and nothing else:", "")
		for _, line in packet.inputs do
			add(line)
		end
		add("", "Read those, and nothing else.")
	elseif packet.siloed then
		add(`Work only in this directory. It holds every file {role} may read, and nothing else. It is a git repository of those files alone, so git there shows what you change; only your files are taken from it, not its commits.`)
	else
		add(`Work only in this directory: a git worktree on the branch {packet.branch}.`)
	end

	if packet.task then
		add("", "## The task", "", packet.task)
	end
	if packet.sections and #packet.sections > 0 then
		add("", "## The brief")
		for _, section in packet.sections do
			add("", `### {section.heading}`, "", section.text)
		end
	end
	local hasRoleGuides = packet.guides ~= nil and #packet.guides > 0
	local hasPackGuides = packet.packGuides ~= nil and #packet.packGuides > 0
	local hasSeatedGuides = packet.seatedGuides ~= nil and #packet.seatedGuides > 0
	if hasRoleGuides or hasPackGuides or hasSeatedGuides then
		add("", "## Guides")
		for _, guide in packet.guides or {} do
			local normalized = (string.gsub(guide.text, "\r\n", "\n"))
			add("", `### {guide.path}`, "", (string.gsub(normalized, "\n+$", "")))
		end
		for _, guide in packet.packGuides or {} do
			local normalized = (string.gsub(guide.text, "\r\n", "\n"))
			add("", `### {guide.pack}/{guide.id}`, "", (string.gsub(normalized, "\n+$", "")))
		end
		for _, guide in packet.seatedGuides or {} do
			local normalized = (string.gsub(guide.text, "\r\n", "\n"))
			add("", `### {guide.pack}/{guide.id}`, "", (string.gsub(normalized, "\n+$", "")))
		end
	end
	if packet.handoffs and #packet.handoffs > 0 then
		add("", "## Handed to you")
		for _, given in packet.handoffs do
			add("", `{given.from} handed you this, also in {given.file}:`, "", given.value)
		end
	end
	if packet.notes and #packet.notes > 0 then
		add("", "## Notes on the files you may read", "", "The reasons behind the code, kept beside it rather than in it.")
		for _, note in packet.notes do
			add("", (string.gsub(note, "\n+$", "")))
		end
	end
	if packet.handoff then
		local given = packet.handoff
		add("", "## The handoff", "", `Someone who cannot read the code will work from what you write, as {given.to}: {given.description}`, "")
		add(`Handoff file: {given.file}`, "", "Write one JSON object to that file, and nothing else, with these fields:", "")
		for _, line in given.fields do
			add(line)
		end
		if given.anchors then
			add("", "Say what a user of the change can rely on. Name no file path outside `decisions[].anchors`, and quote no code.")
			add("For every decision that explains code, include `anchors`: a non-empty list of note anchors (`path`, glob, or `path#Symbol`) naming the code the reason explains; omit `anchors` on decisions that do not explain code. Each anchor must match existing code in the worktree and is used to anchor notes, not handed to the receiver.")
		else
			add("", "Say what a user of the change can rely on. Name no file path, and quote no code.")
		end
		local copyLimit: number? = nil
		if typeof(given.clearance) == "number" then
			copyLimit = given.clearance
		elseif given.clearance == nil and (packet.packet == nil or packet.packet >= 5) then
			if packet.checks == nil then
				copyLimit = clearance.RUN
			else
				for _, check in packet.checks do
					if check.id == "clearance" or check.says == record.CLAIMS.clearance then
						copyLimit = clearance.RUN
						break
					end
				end
			end
		end
		if copyLimit then
			add(clearance.copyRule(copyLimit))
		end
	end

	add("", "## Commands", "")
	local exact = packet.packet == nil or packet.packet >= 10
	local hasBriefCommands = packet.commands ~= nil and #packet.commands > 0
	if exact and hasBriefCommands then
		for _, allowed in packet.commands do
			add(`    {allowed}`)
		end
		add("", "Run them exactly as written from the workspace root; the client refuses any other form, including other slashes, a call operator, or changing directory first.", "")
	else
		for _, allowed in packet.commands or {} do
			add(`- \`{allowed}\``)
		end
	end
	if packet.notesFor then
		add(`- \`{packet.notesFor}\`: the notes on a file, by its path relative to the workspace`)
	end
	if packet.files then
		add(`- \`{packet.files}\`: the files you may read, by their paths relative to the workspace; use it to look around, adding a folder to list only what is under it`)
	end
	if packet.remove then
		add(`- \`{packet.remove} <path>\`: deletes files or folders in your workspace, by their paths relative to it, one or more; the only way to delete, and to move a file, write it where it goes and remove the old one`)
	end
	add(`- \`{packet.show}\`: this packet again`)
	local noteClass: string? = if typeof(packet.noteForbids) == "string"
		then packet.noteForbids
		elseif packet.packet == nil or packet.packet >= 5 then launch.ANYTHING
		else nil
	if noteClass then
		local forbidden = launch.forbids(noteClass)
		local limit = if #forbidden > 0 then ` that may not contain {joinOr(forbidden)}` else ""
		add(`- \`{packet.done}\`: finishes this node; takes an optional \`--note "<text>"\`{limit}`)
	else
		add(`- \`{packet.done}\`: finishes this node`)
	end
	if exact and not hasBriefCommands then
		add("", "Run them exactly as written from the workspace root; the client refuses any other form, including other slashes, a call operator, or changing directory first.")
	end
	if not packet.handoff and not hasBriefCommands then
		add("", "Run no other command.")
	else
		add("", "Run no command but these.")
	end
	if packet.told and not packet.handoff and (packet.packet == nil or packet.packet >= 9) then
		add("A command not on this list is refused by the client; if asked to run one, say so in your commit plan rather than stopping.")
	end

	if packet.checks and #packet.checks > 0 then
		add("", "## Checks", "", "When you finish, the system judges your work by these, in order:", "")
		for _, check in packet.checks do
			add(`- {check.id}: {check.says}`)
		end
	end
	if packet.committing then
		add("", "## Committing", "")
		for _, line in packet.committing do
			add(line)
		end
	elseif packet.plan then
		add("", "## Committing", "")
		for _, line in nodes.COMMIT_PLAN do
			add(line)
		end
		add("", `Commit plan: {packet.plan}`)
	end
	if (packet.feedback and #packet.feedback > 0) or packet.told then
		add("", "## An earlier attempt was not accepted", "")
		for _, item in packet.feedback or {} do
			add(`- {item}`)
		end
		if packet.told then
			if packet.feedback and #packet.feedback > 0 then
				add("")
			end
			if packet.told.from and packet.told.to then
				add(`{packet.told.by}, who sent the work back to {packet.told.to} from {packet.told.from}, said: {packet.told.note}`)
			elseif packet.told.to then
				add(`{packet.told.by}, who sent the work back to {packet.told.to}, said: {packet.told.note}`)
			else
				add(`{packet.told.by}, who sent the node back to you, said: {packet.told.note}`)
			end
		end
	end
	if packet.committed then
		add("", "## Already committed", "", "Earlier visits of this node made these commits, which are on the branch:", "")
		for _, made in packet.committed do
			add(`- {string.sub(made.sha, 1, 7)} {made.subject}`)
		end
		add("", "They stay as they are. Your commit plan commits only what you change now, as new commits after them.")
		add("A plan with no commits is refused, so an attempt that changes nothing fails.")
	end
	if packet.inherited then
		add("", "## What earlier attempts left", "", "Your workspace holds these changes, which earlier attempts of this node made and nothing committed:", "")
		for _, group in packet.inherited do
			local who = if group.attempt > 0 then `attempt {group.attempt}` else "an earlier attempt"
			for _, path in group.files do
				add(`- {path}, left by {who}`)
			end
		end
		add("", "They are yours to keep, revise or undo.")
		if packet.plan then
			add("Your commit plan commits whatever you leave changed, so name each of them you keep in it.")
		end
	end
	add("", "## When you are done", "", "Run this once, and stop when it says so:", "", `    {packet.done}`, "")
	add("Add `--note \"<text>\"` to say anything the person reviewing the work should read.")
	return table.concat(out, "\n") .. "\n"
end

session.render = nodes.render
handoff.render = nodes.render

nodes.session = table.freeze(session)
nodes.handoff = table.freeze(handoff)

return table.freeze(nodes)
