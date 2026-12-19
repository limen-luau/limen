--!strict
-- Gate snapshots: the run state written to `runs/<run>/snapshots/<node>-<attempt>.json`,
-- outside the worktree, before any gate node runs. Gives a check script
-- everything it needs without exposing internal run state or tools.

local runtime = require("@runtime")
local schema = require("@schema")

local status = require("./status")
local types = require("./types")

local OWN = ".jig/"

local snapshot = {}

export type Input = {
	run: types.Run & { dir: string },
	node: types.Node,
	attempt: number,
	state: { [string]: any },
	sharedState: { [string]: any },
	handoffs: { [string]: unknown },
	checkpointHandoffs: { [string]: unknown },
	judging: { node: string, attempt: number }?,
	agentRole: string?,
}

local function array(items: { any }?): { any }
	local list: { any } = {}
	for _, item in items or {} do
		table.insert(list, item)
	end
	return runtime.jsonArray(list)
end

-- Loads the target and its composed pack when the run names one.
local function packOf(run: types.Run, state: { [string]: any }, shared: { [string]: any }): (schema.Target?, schema.LoadedPack?)
	local brief = state.brief or shared.brief
	local targetId = (typeof(brief) == "table" and brief.target)
		or (run.pins and run.pins.target)
		or run.inputs.target
	if typeof(targetId) ~= "string" or targetId == "" then
		return nil, nil
	end
	local targetFile = `{run.root}/targets/{targetId}.json`
	if not runtime.isFile(targetFile) then
		return nil, nil
	end
	local target = schema.load.target(targetFile)
	if not target then
		return nil, nil
	end
	local packId, packVersion = string.match(target.pack, "^([^@]+)@(.+)$")
	if not packId then
		return target, nil
	end
	local packDir = `{run.root}/packs/{packId}`
	if not runtime.isFile(`{packDir}/pack.json`) then
		return target, nil
	end
	local loaded = schema.load.pack(packDir)
	if not loaded or loaded.pack.id ~= packId or loaded.pack.version ~= packVersion then
		return target, nil
	end
	return target, loaded
end

-- Uncommitted changes in `dir`, from `git status --porcelain=v1 -z`,
-- excluding jig's own folder.
local function changedOf(dir: string): { schema.ChangedFile }
	local out: { schema.ChangedFile } = {}
	local entries = status.read(function(program: string, args: { string })
		return runtime.run(program, args)
	end, dir, { "--untracked-files=all" })
	for _, entry in entries or {} do
		if string.sub(entry.path, 1, #OWN) ~= OWN then
			table.insert(out, { code = entry.code, path = entry.path })
		end
	end
	return runtime.jsonArray(out) :: { schema.ChangedFile }
end

-- Every path reported by the client's tool calls for the attempt being judged,
-- or across all recorded sessions when no attempt is named.
local function pathsOf(state: { [string]: any }, shared: { [string]: any }, judging: { node: string, attempt: number }?): { string }
	local sessions = if typeof(state.sessions) == "table" then state.sessions else shared.sessions
	local seen: { [string]: boolean } = {}
	local out: { string } = {}
	for _, session in if typeof(sessions) == "table" then sessions else {} do
		if judging and (session.node ~= judging.node or session.attempt ~= judging.attempt) then
			continue
		end
		for _, event in if typeof(session.events) == "table" then session.events else {} do
			if event.kind == "call" and typeof(event.paths) == "table" then
				for _, path in event.paths do
					if typeof(path) == "string" and path ~= "" and not seen[path] then
						seen[path] = true
						table.insert(out, path)
					end
				end
			end
		end
	end
	table.sort(out)
	return runtime.jsonArray(out) :: { string }
end

-- The role's id and scope resolved for the run's target, when known.
local function roleOf(
	roleId: string?,
	target: schema.Target?,
	loaded: schema.LoadedPack?
): schema.SnapshotRole?
	if typeof(roleId) ~= "string" or roleId == "" then
		return nil
	end
	if not string.match(roleId, "^[a-z][a-z0-9%-]*$") or string.find(roleId, "--", 1, true) or string.sub(roleId, -1) == "-" then
		return nil
	end
	local targetId = if target then target.id else nil
	local found: schema.Role? = nil
	for _, role in if loaded then loaded.roles else {} do
		if role.id == roleId then
			found = role
			break
		end
	end
	if not found then
		return {
			id = roleId,
			owns = array({}) :: { string },
			reads = { targets = array({}) :: { string }, pack = array({}) :: { string } },
			forbids = { paths = array({}) :: { string }, vocabulary = array({}) :: { string } },
			exposes = array({}) :: { string },
		}
	end
	local owns = if targetId then found.owns[targetId] else nil
	local readsTargets = if targetId then found.reads.targets[targetId] else nil
	local forbidsPaths = if targetId then found.forbids.paths[targetId] else nil
	local exposes = if targetId then found.exposes[targetId] else nil
	return {
		id = found.id,
		owns = array(owns) :: { string },
		reads = {
			targets = array(readsTargets) :: { string },
			pack = array(found.reads.pack) :: { string },
		},
		forbids = {
			paths = array(forbidsPaths) :: { string },
			vocabulary = array(found.forbids.vocabulary) :: { string },
		},
		exposes = array(exposes) :: { string },
	}
end

-- Every composed policy of the pack, with empty lists preserved as JSON arrays.
local function policiesOf(loaded: schema.LoadedPack?): { [string]: schema.ComposedPolicy }
	local out: { [string]: schema.ComposedPolicy } = {}
	if not loaded then
		return out
	end
	for kind, composed in loaded.policies do
		local layers = {}
		for _, layer in composed.layers do
			table.insert(layers, { pack = layer.pack, source = layer.source })
		end
		local rules = {}
		for _, rule in composed.rules do
			table.insert(rules, rule)
		end
		out[kind] = {
			kind = composed.kind,
			layers = runtime.jsonArray(layers) :: any,
			rules = runtime.jsonArray(rules) :: any,
		}
	end
	return out
end

-- The handoff file path for the run, when one exists: the judged attempt's
-- pending handoff file (from its packet), else an accepted handoff file under
-- `runs/<run>/handoffs/`.
local function handoffOf(input: Input): string?
	local dir = input.run.dir
	local senders: { string } = {}
	for sender in input.handoffs do
		table.insert(senders, sender)
	end
	table.sort(senders)
	for _, sender in senders do
		local saved = `{dir}/handoffs/{sender}.json`
		if runtime.isFile(saved) then
			return saved
		end
		local packetFile = `{dir}/packets/{sender}-{input.attempt}.json`
		if runtime.isFile(packetFile) then
			local ok, packet = pcall(runtime.jsonDecode, runtime.readFile(packetFile))
			if ok and typeof(packet) == "table" then
				local given = (packet :: any).handoff
				if typeof(given) == "table" and typeof(given.file) == "string" and runtime.isFile(given.file) then
					return given.file
				end
			end
		end
	end
	local stored: { string } = {}
	for sender in input.checkpointHandoffs do
		table.insert(stored, sender)
	end
	table.sort(stored)
	for _, sender in stored do
		local saved = `{dir}/handoffs/{sender}.json`
		if runtime.isFile(saved) then
			return saved
		end
	end
	return nil
end

-- Builds the snapshot table for a gate node run.
function snapshot.build(input: Input): schema.Snapshot
	local run, state, shared = input.run, input.state, input.sharedState
	local worktree = if typeof(state.worktree) == "table" then state.worktree elseif typeof(shared.worktree) == "table" then shared.worktree else nil
	local worktreeDir: string? = if worktree and typeof(worktree.dir) == "string" and worktree.dir ~= "" then worktree.dir else nil
	local base: string? = if worktree and typeof(worktree.commit) == "string" and worktree.commit ~= ""
		then worktree.commit
		elseif run.pins and typeof(run.pins.base) == "string" and run.pins.base ~= "" then run.pins.base
		else nil
	local head: string? = nil
	if worktreeDir then
		local res = runtime.run("git", { "-C", worktreeDir, "rev-parse", "HEAD" })
		if res.ok then
			local trimmed = string.gsub(res.stdout, "%s+$", "")
			if trimmed ~= "" then
				head = trimmed
			end
		end
	end
	local briefState = if typeof(state.brief) == "table" then state.brief elseif typeof(shared.brief) == "table" then shared.brief else nil
	local briefPath: string? = if briefState and typeof(briefState.path) == "string" and briefState.path ~= ""
		then briefState.path
		elseif typeof(run.inputs.brief) == "string" and run.inputs.brief ~= "" then run.inputs.brief
		else nil
	local target, loaded = packOf(run, state, shared)
	local roleId: string? = input.node.role
		or input.agentRole
		or (if briefState and typeof(briefState.role) == "string" then briefState.role else nil)
	return {
		version = 1,
		run = run.id,
		node = input.node.id,
		attempt = input.attempt,
		worktree = worktreeDir,
		base = base,
		head = head,
		changed = if worktreeDir then changedOf(worktreeDir) else runtime.jsonArray({}) :: { schema.ChangedFile },
		paths = pathsOf(state, shared, input.judging),
		role = roleOf(roleId, target, loaded),
		policies = policiesOf(loaded),
		brief = briefPath,
		handoff = handoffOf(input),
	}
end

-- Writes the snapshot to `runs/<run>/snapshots/<node>-<attempt>.json` and
-- returns its path and data.
function snapshot.write(input: Input): (string, schema.Snapshot)
	local dir = `{input.run.dir}/snapshots`
	if not runtime.isDir(dir) then
		runtime.makeDir(dir)
	end
	local data = snapshot.build(input)
	local path = `{dir}/{input.node.id}-{input.attempt}.json`
	runtime.writeFile(path, runtime.jsonEncode(data) .. "\n")
	return path, data
end

return table.freeze(snapshot)
