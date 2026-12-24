--!strict
-- The limen command line.
--
--   lune run limen validate <pack directory>   validate a pack, every file it names,
--                                            and its roles' boundaries in every
--                                            target pinned to it
--   lune run limen validate <target file>      validate a target, its pack, and the
--                                            boundaries of that pack's roles in it
--   lune run limen scope check [target]        map every tracked file of a target,
--                                            or of every target, to its one owner
--   lune run limen run <workflow> [--input <name>=<value>]... [--policy interactive | chained]
--                    [--launcher <id> [--bare]] run a workflow from workflows/, or from a
--                                            file, into runs/<id>/
--   lune run limen run --resume <id> [--answer <option> [--note <text>]] [--launcher <id> | none]
--                                            continue a run that stopped mid-node or
--                                            waits on a question; a note is kept
--                                            with the answer. With no launcher
--                                            named, on the one the run last ran;
--                                            none waits for a client
--   lune run limen run --resume <id> --recheck <node> --note <why>
--                                            judge a failed agent node again on its
--                                            workspace as it stands, its checks and
--                                            nothing else; the run goes on when they
--                                            pass
--   lune run limen brief validate <brief>      check a brief: every field and section,
--                                            and the commands under Done when
--   lune run limen brief check <brief> --target <id>
--                                            check a brief against its target without
--                                            a run: its role, base and workflow there,
--                                            each Done when command, and what a run
--                                            would meet, listed apart
--   lune run limen checks <target> --checkout <dir>
--                                            run the target's setup and checks in a
--                                            worktree of it, with its environment
--   lune run limen commits check <range> --target <id>
--                                            every commit in a range of the target's
--                                            checkout against its composed commit
--                                            policy, each finding naming its rule
--   lune run limen init <repo> [--id <id>]
--                                            draft .limen/limen.json and a pack
--                                            extending base into a repository,
--                                            marked for review, and exclude
--                                            .limen/ in .git/info/exclude
--   lune run limen install <target dir>        fetch every sourced pack named by
--                                            the target into .limen/local/packs/<id>/
--                                            and write .limen/limen.lock
--   lune run limen notes for <target> <path> [--notes <dir>] [--checkout <dir>]
--                                            the notes for a file, each with the
--                                            anchor that matched; --checkout reads
--                                            the file from a run's worktree
--   lune run limen notes check <target> [--notes <dir>]
--                                            every note's anchors name something
--   lune run limen notes baseline <target>     planning references in the target's
--                                            comments, and how long its comment
--                                            blocks run: doc, module documentation
--                                            and implementation apart
--   lune run limen queue run --target <id | file>... --parallel <n> --launcher <id>
--                          [--policy interactive | chained] [--retries <n>]
--                          [--min-free <GB>] [--queue <name>]
--                                            work the briefs queued on the targets,
--                                            n runs at a time, each a limen run process;
--                                            started again, it resumes what it began
--   lune run limen queue summary [<queue>]     what a queue did, the latest by default:
--                                            each brief by how its run stands, the
--                                            cost, and the flags left unanswered,
--                                            read from the run records
--   lune run limen run show <id>               print a run from its directory
--   lune run limen run diff <id> <id>          two runs' visits side by side
--   lune run limen runs [--target <id | dir>]  list runs and limen/* branches for a target
--   lune run limen runs prune [--target <id | dir>]
--                                            remove ended worktrees and merged limen/* branches
--   lune run limen runs open <id>              restore a run's worktree on its branch
--   lune run limen runs report [--target <id>] [--since <date>] [--json]
--                                            per role, launcher and model metrics
--                                            read from every record.json
--   lune run limen catalog [--packs <dir>]... [--target <dir>] [--format markdown | json]
--                                            generated catalog of sockets, packs, matrix,
--                                            and optional target layers and seats
--   lune run limen docs list <target> [--kind <id>] [--format text | json]
--                                            list typed documents under the target's document root
--   lune run limen docs show <target> <path> [--format text | json]
--                                            print a document's kind, key, status, fields, references and sections
--   lune run limen docs check <target> [--kind <id>] [--format text | json]
--                                            validate documents against their kinds' schemas, sections, keys and links
--   lune run limen docs import <target> <dir> --as <pack>/<kind> [--to <seat key>] [--dry-run]
--                                            convert and validate existing Markdown files into a seat folder
--   lune run limen workspace check [<dir>]     validate limen-workspace.json and that each listed target loads
--   lune run limen coordinate [--workspace <dir>] [--format text | json]
--                                            read-only live state across a workspace's targets or the current target
--
-- Options, for running on fixtures instead of a real checkout:
--   --files <list>   a file of paths, one per line, in place of `git ls-files`
--   --pack <dir>     the pack to use in place of the one the target pins
--                    (scope check only; its id and version must match the pin)

local brief = require("@brief")
local catalog = require("@catalog")
local commitRules = require("@conventions/commits")
local coordinate = require("@coordinate")
local docs = require("@docs")
local lookup = require("@planning/lookup")
local notes = require("@notes")
local planning = require("@planning")
local queue = require("@queue")
local runs = require("@runs")
local sourceComments = require("@notes/comments")
local runtime = require("@runtime")
local schema = require("@schema")
local scope = require("@scope")
local steps = require("@workspace/steps")
local workflow = require("@workflow")
local workflowCommand = require("@workflow/command")
local work = require("@work")
local workspace = require("@workspace")

local TARGETS = "targets"

local function usage(): never
	runtime.eprint("usage: lune run limen validate <pack directory | target file | project directory> [--files <list>]")
	runtime.eprint("       lune run limen scope check [target] [--files <list>] [--pack <dir>]")
	runtime.eprint("       lune run limen brief validate <brief>")
	runtime.eprint("       lune run limen brief check <brief> --target <id | file | dir>")
	runtime.eprint("       lune run limen checks <target> --checkout <dir>")
	runtime.eprint("       lune run limen commits check <range> --target <id | file | dir>")
	runtime.eprint("       lune run limen init <repo> [--id <id>]")
	runtime.eprint("       lune run limen install <target dir>")
	runtime.eprint("       lune run limen notes for <target> <path> [--notes <dir>]")
	runtime.eprint("       lune run limen notes check <target> [--notes <dir>]")
	runtime.eprint("       lune run limen notes baseline <target>")
	for _, line in workflowCommand.USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in workflowCommand.WORK_USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in queue.USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in runs.USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in catalog.USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in docs.USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in coordinate.WORKSPACE_USAGE do
		runtime.eprint(`       {line}`)
	end
	for _, line in coordinate.USAGE do
		runtime.eprint(`       {line}`)
	end
	return runtime.exit(2)
end

local OPTIONS = {
	notes = true,
	files = true,
	pack = true,
	target = true,
	id = true,
	checkout = true,
}

-- Positional arguments and the value of each `--name value` option.
local positional: { string }, options: { [string]: string } = {}, {}
do
	local index = 1
	-- `limen run`, `limen work`, `limen queue`, `limen runs`, `limen catalog`, `limen docs`, `limen workspace` and `limen coordinate` read their own arguments.
	while
		index <= #runtime.args
		and runtime.args[1] ~= "run"
		and runtime.args[1] ~= "work"
		and runtime.args[1] ~= "queue"
		and runtime.args[1] ~= "runs"
		and runtime.args[1] ~= "catalog"
		and runtime.args[1] ~= "docs"
		and runtime.args[1] ~= "workspace"
		and runtime.args[1] ~= "coordinate"
	do
		local arg = runtime.args[index]
		local name = string.match(arg, "^%-%-(.+)$")
		if name then
			if not OPTIONS[name] or runtime.args[index + 1] == nil then
				usage()
			end
			options[name] = runtime.args[index + 1]
			index += 2
		else
			table.insert(positional, arg)
			index += 1
		end
	end
end

local function fail(issues: { string }, subject: string): never
	for _, issue in issues do
		runtime.print(issue)
	end
	runtime.print(`{subject}: {#issues} issue(s)`)
	return runtime.exit(1)
end

-- This repository's root, from where this script is: target files and the
-- paths in them resolve against it, so a server started from any directory
-- finds its targets.
local function root(): string
	local source = string.gsub(debug.info(1, "s"), "\\", "/")
	return string.match(source, "^(.*)/[^/]*$") or "."
end

-- This repository's root as an absolute path.
local function absoluteRoot(): string
	local here = root()
	if not string.match(here, "^%a:") and not string.match(here, "^/") then
		here = `{(string.gsub(runtime.cwd(), "\\", "/"))}/{here}`
	end
	here = string.gsub(here, "/%./", "/") :: string
	here = string.gsub(here, "/%.$", "") :: string
	return here
end

-- The context root for CLI target ids: the working directory when it holds
-- both `targets/` and `packs/` (such as a fixture root or this repository),
-- else this repository's root.
local function cliRoot(): string
	if runtime.isDir(TARGETS) and runtime.isDir("packs") then
		return schema.locate.absolute(".")
	end
	return absoluteRoot()
end

-- Pack-loading options for a target loaded from `targetFile`.
local function packOptions(targetFile: string): schema.PackForOptions
	return schema.load.packOptionsFor(targetFile, absoluteRoot(), cliRoot())
end

-- A target's files: the `--files` list when given, else what git tracks.
local function filesOf(target: schema.Target, targetFile: string?): ({ string }?, string?)
	if options.files then
		return scope.listed(options.files)
	end
	local checkout = if targetFile then schema.locate.checkout(target, targetFile, cliRoot()) else target.path
	return scope.tracked(checkout)
end

-- Boundary issues for `roles` in each of `targets`, and a line per target checked.
local function boundaries(roles: { schema.Role }, targets: { schema.Target }, targetFile: string?): ({ string }, { string })
	if #targets == 0 then
		return {}, {}
	end
	local ids = {}
	for _, target in targets do
		table.insert(ids, target.id)
	end
	local issues, lines = scope.targetsNamed(roles, ids), {}
	for _, target in targets do
		local files, problem = filesOf(target, targetFile)
		if not files then
			table.insert(issues, `target {target.id}: {problem}`)
		else
			local found = scope.boundaries(roles, target.id, files)
			table.move(found, 1, #found, #issues + 1, issues)
			table.insert(lines, `boundaries hold in {target.id} across {#files} file(s)`)
		end
	end
	return issues, lines
end

-- Every workflow's nodes, registered by the modules that hold them.
local function implementations(): workflow.Implementations
	local registry = workflow.implementations()
	work.register(registry)
	return registry
end

-- What a composed pack is made of, a line each, and what a person is to check.
local function describeLayers(loaded: schema.LoadedPack): { string }
	local lines = {}
	local names = {}
	for _, layer in loaded.layers do
		table.insert(names, (if layer.person then "the person's layer " else "") .. `{layer.id}@{layer.version}`)
	end
	if #names > 1 then
		table.insert(lines, `composed from {table.concat(names, ", then ")}`)
	end
	if loaded.person then
		table.insert(lines, `the person's layer is {loaded.person.dir}`)
	else
		table.insert(lines, `no person's layer: set {schema.person.VARIABLE} to a pack directory, or keep one at ~/.config/limen/person`)
	end
	for _, role in loaded.roles do
		local binds = false
		for _, globs in role.owns do
			binds = binds or #globs > 0
		end
		if not binds then
			table.insert(lines, `role {role.id} owns nothing in any target: a later layer binds it, or no run uses it`)
		end
	end
	local kinds = {}
	for kind in loaded.policies do
		table.insert(kinds, kind)
	end
	table.sort(kinds)
	for _, kind in kinds do
		local policy = loaded.policies[kind]
		local ids = {}
		for _, rule in policy.rules do
			table.insert(ids, rule.id)
		end
		table.insert(lines, `policy {kind}: {#policy.rules} rule(s), {table.concat(ids, ", ")}`)
	end
	for _, item in loaded.pack.review or {} do
		table.insert(lines, `to review: {item}`)
	end
	return lines
end

local function validatePack(dir: string)
	local loaded, issues = schema.load.pack(dir, { packs = `{absoluteRoot()}/packs` })
	if not loaded then
		fail(issues, dir)
		return
	end
	local pack = loaded.pack
	if loaded.policies.commits then
		local problems = commitRules.validate(loaded.policies.commits)
		table.move(problems, 1, #problems, #issues + 1, issues)
	end
	if loaded.policies.comments then
		local problems = sourceComments.validate(loaded.policies.comments)
		table.move(problems, 1, #problems, #issues + 1, issues)
	end
	local registry = implementations()
	local overridden = {}
	for id in loaded.workflows do
		table.insert(overridden, id)
	end
	table.sort(overridden)
	for _, id in overridden do
		local _, problems = workflow.load(loaded.workflows[id], registry, root())
		for _, problem in problems do
			table.insert(issues, `pack.workflows.{id}: {problem}`)
		end
	end
	local targetsDir = `{cliRoot()}/{TARGETS}`
	local all, targetIssues = if runtime.isDir(targetsDir) then scope.targets(targetsDir) else {}, {}
	if #targetIssues > 0 then
		fail(targetIssues, targetsDir)
		return
	end
	local pinned = {}
	for _, target in all do
		local pinnedId = schema.packid.parseRef(target.pack)
		if pinnedId == pack.id then
			if target.pack ~= `{pack.id}@{pack.version}` then
				table.insert(issues, `target {target.id}: target.pack: pinned to {target.pack}, but {dir} is {pack.id}@{pack.version}`)
			end
			table.insert(pinned, target)
		end
	end
	local found, lines = boundaries(loaded.roles, pinned)
	table.move(found, 1, #found, #issues + 1, issues)
	if #issues > 0 then
		fail(issues, dir)
		return
	end
	runtime.print(`pack {pack.id}@{pack.version} is valid: {#loaded.roles} role(s)`)
	if #pinned == 0 then
		runtime.print("no target pins this pack, so no boundaries were checked")
	end
	for _, line in lines do
		runtime.print(line)
	end
	for _, line in describeLayers(loaded) do
		runtime.print(line)
	end
end

local function validateTarget(subject: string)
	local file = schema.locate.target(cliRoot(), subject)
	local target, issues = schema.load.target(file)
	if not target then
		fail(issues, file)
		return
	end
	local active, activeIssues = schema.load.activePacks(target, packOptions(file))
	if not active then
		fail(activeIssues, file)
		return
	end
	local loaded = active.pack
	local found, lines = boundaries(loaded.roles, { target }, file)
	if #found > 0 then
		fail(found, file)
		return
	end
	runtime.print(`target {target.id} is valid: {target.path}, pinned to {target.pack}, integrating by {target.integrate or "branch"}`)
	if target.integrate == "pull-request" then
		runtime.print("integrating by pull request is declared and not built, so a run of this target is refused")
	end
	for _, line in lines do
		runtime.print(line)
	end
	for _, item in target.review or {} do
		runtime.print(`to review: {item}`)
	end
end

local function installPacks(subject: string)
	local file = schema.locate.target(cliRoot(), subject)
	local target, issues = schema.load.target(file)
	if not target then
		fail(issues, file)
		return
	end
	local installed, installIssues = schema.install.run(target, file)
	if not installed then
		fail(installIssues, file)
		return
	end
	if #installed == 0 then
		runtime.print(`{target.id}: no sourced packs to install`)
		return
	end
	for _, entry in installed do
		runtime.print(`installed {entry.id}@{entry.version} from {entry.source} ({string.sub(entry.commit, 1, 7)}) into {entry.dir}`)
	end
	runtime.print(`wrote {schema.install.lockFileFor(file)} ({#installed} pack(s))`)
end

-- Prints one target's ownership and returns whether it has no gap and no overlap.
local function check(target: schema.Target, targetFile: string): boolean
	local loaded, issues = scope.packFor(target, options.pack, packOptions(targetFile))
	if not loaded then
		for _, issue in issues do
			runtime.print(`{target.id}: {issue}`)
		end
		return false
	end
	local files, problem = filesOf(target, targetFile)
	if not files then
		runtime.print(`{target.id}: {problem}`)
		return false
	end
	local result = scope.ownership(loaded.roles, target.id, files)
	for _, path in result.unmapped do
		runtime.print(`{target.id}: unmapped: {path}: no role owns it`)
	end
	for _, shared in result.shared do
		runtime.print(`{target.id}: owned by more than one role: {shared.path}: {table.concat(shared.roles, ", ")}`)
	end
	runtime.print(
		`{target.id}: {result.tracked} tracked, {result.mapped} mapped, {#result.unmapped} unmapped, {#result.shared} owned by more than one role`
	)
	return #result.unmapped == 0 and #result.shared == 0
end

local function scopeCheck(subject: string?)
	local entries: { { target: schema.Target, file: string } } = {}
	if subject then
		local file = schema.locate.target(cliRoot(), subject)
		local target, issues = schema.load.target(file)
		if not target then
			fail(issues, file)
			return
		end
		table.insert(entries, { target = target, file = file })
	else
		if options.files or options.pack then
			-- One file list or pack cannot stand in for every target at once.
			usage()
			return
		end
		local base = cliRoot()
		local targetsDir = `{base}/{TARGETS}`
		local all, issues = scope.targets(targetsDir)
		if #issues > 0 then
			fail(issues, targetsDir)
			return
		end
		for _, target in all do
			table.insert(entries, { target = target, file = schema.locate.target(base, target.id) })
		end
	end
	local ok = true
	for _, entry in entries do
		ok = check(entry.target, entry.file) and ok
	end
	if not ok then
		runtime.print("every tracked file must have exactly one owning role")
		runtime.exit(1)
	end
end

-- A target by id, file or project directory, its checkout, its notes and its
-- target file.
local function notesOf(subject: string): (schema.Target, string, { notes.Note }, string)
	local file = schema.locate.target(cliRoot(), subject)
	local loaded, issues = schema.load.target(file)
	if not loaded then
		fail(issues, file)
	end
	local target = loaded :: schema.Target
	local checkout = schema.locate.checkout(target, file, cliRoot())
	local dir = options.notes or notes.dir(checkout, target)
	local found, problems = notes.load(runtime, dir)
	if #problems > 0 then
		fail(problems, dir)
	end
	return target, checkout, found, file
end

local function notesFor(subject: string, path: string)
	local _, checkout, all = notesOf(subject)
	-- A run's worktree or workspace, when the file is read there.
	local full = `{options.checkout or checkout}/{path}`
	local text = if runtime.isFile(full) then runtime.readFile(full) else nil
	local found = notes.forFile(all, path, text)
	-- Nothing at all when no note applies: a harness hands whatever this
	-- prints to the session, and Lute has no stderr to say it on.
	if #found == 0 then
		return
	end
	for _, match in found do
		runtime.print(notes.render(match))
	end
end

local function notesCheck(subject: string)
	local target, checkout, all = notesOf(subject)
	local tracked, problem = scope.tracked(checkout)
	if not tracked then
		fail({ problem :: string }, target.id)
		return
	end
	local issues = notes.check(all, tracked, function(path: string): string
		return runtime.readFile(`{checkout}/{path}`)
	end)
	if #issues > 0 then
		fail(issues, `notes for {target.id}`)
		return
	end
	local anchors = 0
	for _, note in all do
		anchors += #note.anchors
	end
	runtime.print(`{#all} note(s) for {target.id}, {anchors} anchor(s), each naming something`)
end

local function notesBaseline(subject: string)
	local target, checkout, _, targetFile = notesOf(subject)
	local tracked, problem = scope.tracked(checkout)
	if not tracked then
		fail({ problem :: string }, target.id)
		return
	end
	local byTop: { [string]: number } = {}
	local tops: { string } = {}
	local files = 0
	-- Per kind: lines holding a reference, references, blocks, and block sizes.
	local kinds: {
		[string]: {
			lines: number,
			references: number,
			blocks: number,
			sizes: { [number]: number },
			privateSizes: { [number]: number },
		},
	} = {
		doc = { lines = 0, references = 0, blocks = 0, sizes = {}, privateSizes = {} },
		module = { lines = 0, references = 0, blocks = 0, sizes = {}, privateSizes = {} },
		implementation = { lines = 0, references = 0, blocks = 0, sizes = {}, privateSizes = {} },
	}
	for _, path in tracked do
		if sourceComments.language(path) then
			files += 1
			local text = runtime.readFile(`{checkout}/{path}`)
			local found = sourceComments.lines(path, text)
			local publicDocs = sourceComments.publicDocBlocks(path, text, found)
			local kindOf: { [number]: string } = {}
			for _, entry in found do
				kindOf[entry.block] = entry.kind
				local refs = sourceComments.references(entry.text)
				if #refs > 0 then
					local tally = kinds[entry.kind]
					tally.lines += 1
					tally.references += #refs
					local top = string.match(path, "^([^/]+)/") or "."
					if not byTop[top] then
						table.insert(tops, top)
					end
					byTop[top] = (byTop[top] or 0) + 1
				end
			end
			for block, size in sourceComments.blocks(found) do
				local kind = kindOf[block]
				local tally = kinds[kind]
				tally.blocks += 1
				tally.sizes[size] = (tally.sizes[size] or 0) + 1
				if kind == "doc" and not publicDocs[block] then
					tally.privateSizes[size] = (tally.privateSizes[size] or 0) + 1
				end
			end
		end
	end
	table.sort(tops)
	local doc, module, implementation = kinds.doc, kinds.module, kinds.implementation
	runtime.print(
		`{target.id}: {doc.lines + module.lines + implementation.lines} comment line(s) hold {doc.references + module.references + implementation.references} planning reference(s), in {files} Rust and Luau file(s): {doc.lines} in doc comments, {module.lines} in module documentation, {implementation.lines} in implementation comments`
	)
	for _, top in tops do
		runtime.print(`  {top}/  {byTop[top]} line(s)`)
	end
	local loaded = scope.packFor(target, nil, packOptions(targetFile))
	local limits: sourceComments.Limits = if loaded then sourceComments.limits(loaded.policies.comments) else {}
	local bands = { { 1, 1 }, { 2, 3 }, { 4, 6 }, { 7, 10 }, { 11, 20 }, { 21, math.huge } }
	for _, kind in { "doc", "module", "implementation" } do
		local tally = kinds[kind]
		local shown = {}
		for _, band in bands do
			local count = 0
			for size, n in tally.sizes do
				if size >= band[1] and size <= band[2] then
					count += n
				end
			end
			table.insert(shown, `{band[1]}{if band[2] == math.huge then "+" elseif band[2] ~= band[1] then "-" .. band[2] else ""}: {count}`)
		end
		local kindLimit: number? = if kind == "doc"
			then limits.doc
			elseif kind == "module" then limits.module
			else limits.implementation
		local limited: string
		if kindLimit then
			local countSizes = if kind == "doc" and not limits.docPublic then tally.privateSizes else tally.sizes
			local over = 0
			for size, n in countSizes do
				if size > kindLimit then
					over += n
				end
			end
			limited = `longer than the limit of {kindLimit} line(s): {over}`
		else
			limited = "no limit"
		end
		local label = if kind == "module" then "module documentation" else `{kind} comments`
		runtime.print(`{label}: {tally.blocks} block(s); {limited}; lines per block: {table.concat(shown, ", ")}`)
	end
end

-- A brief, checked: every field and section it must have, named when missing.
local function validateBrief(file: string)
	if not runtime.isFile(file) then
		fail({ `{file} does not exist` }, file)
		return
	end
	local parsed, issues = brief.parse(runtime.readFile(file))
	if not parsed then
		fail(issues, file)
		return
	end
	runtime.print(`brief {parsed.id} is valid: {parsed.role} in {parsed.target} from {parsed.base}, {#parsed.commands} Done when command(s), {#parsed.allow} allowed command(s)`)
end

-- Every commit in `range` of a target's checkout, against the commit policy
-- its pack composes: the same evaluator the commit-rules gate and the commit
-- plan call, so a hook can call it too.
local function commitsCheck(range: string)
	local id = options.target
	if not id then
		usage()
		return
	end
	local file = schema.locate.target(cliRoot(), id)
	local target, issues = schema.load.target(file)
	if not target then
		fail(issues, file)
		return
	end
	local loaded, packIssues = scope.packFor(target, options.pack, packOptions(file))
	if not loaded then
		fail(packIssues, file)
		return
	end
	local policy, problem = commitRules.policyIn(loaded)
	if not policy then
		fail({ problem :: string }, target.id)
		return
	end
	local checkout = schema.locate.checkout(target, file, cliRoot())
	local args = { "-C", checkout }
	local logArgs = commitRules.logArgs(range)
	table.move(logArgs, 1, #logArgs, 3, args)
	local log = runtime.run("git", args)
	if not log.ok then
		fail({ `git log {range} in {checkout}: {(string.gsub(log.stderr, "%s+$", ""))}` }, target.id)
		return
	end
	local checked, broken = commitRules.log(policy, log.stdout)
	local layers = {}
	for _, layer in policy.layers do
		table.insert(layers, layer.pack)
	end
	for _, commit in broken do
		runtime.print(`{string.sub(commit.sha, 1, 7)} {commit.subject}`)
		for _, line in commit.problems do
			runtime.print(`    {line}`)
		end
	end
	runtime.print(`{checked} commit(s) in {range}, {#broken} breaking the commit policy of {table.concat(layers, " and ")}`)
	if #broken > 0 then
		runtime.exit(1)
	end
end

local function hasLimenExclude(text: string): boolean
	for line in string.gmatch(text .. "\n", "([^\r\n]*)\r?\n") do
		local trimmed = string.match(line, "^%s*(.-)%s*$")
		if trimmed == ".limen/" or trimmed == ".limen" or trimmed == "/.limen/" or trimmed == "/.limen" then
			return true
		end
	end
	return false
end

local function absolute(path: string): string
	local normalized = string.gsub(path, "\\", "/") :: string
	if not string.match(normalized, "^%a:") and not string.match(normalized, "^/") then
		normalized = `{(string.gsub(runtime.cwd(), "\\", "/"))}/{normalized}`
	end
	local parts = {}
	for part in string.gmatch(normalized, "[^/]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return (if string.match(normalized, "^/") then "/" else "") .. table.concat(parts, "/")
end

-- Compact JSON laid out a value to a line, tab-indented, for a person to edit.
local function pretty(compact: string): string
	local out, depth, quoted, index = {}, 0, false, 1
	local function newline()
		table.insert(out, "\n" .. string.rep("\t", depth))
	end
	while index <= #compact do
		local char = string.sub(compact, index, index)
		if quoted then
			table.insert(out, char)
			if char == "\\" then
				index += 1
				table.insert(out, string.sub(compact, index, index))
			elseif char == '"' then
				quoted = false
			end
		elseif char == '"' then
			quoted = true
			table.insert(out, char)
		elseif char == "{" or char == "[" then
			local close = if char == "{" then "}" else "]"
			if string.sub(compact, index + 1, index + 1) == close then
				table.insert(out, char .. close)
				index += 1
			else
				table.insert(out, char)
				depth += 1
				newline()
			end
		elseif char == "}" or char == "]" then
			depth -= 1
			newline()
			table.insert(out, char)
		elseif char == "," then
			table.insert(out, char)
			newline()
		elseif char == ":" then
			table.insert(out, ": ")
		else
			table.insert(out, char)
		end
		index += 1
	end
	return table.concat(out) .. "\n"
end

-- A drafted target and pack inside a repository's `.limen/` folder: `.limen/limen.json`
-- with its local `./packs/<id>` pack, the checks its manifests imply and the
-- default integration; a pack extending base whose engineer owns the tracked
-- tree and whose technical writer owns its documentation; and `.limen/` added to
-- `.git/info/exclude` (never `.gitignore`). Everything is listed for review.
local function init(repo: string)
	local checkout = absolute(repo)
	local tracked, problem = scope.tracked(checkout)
	if not tracked then
		fail({ problem :: string }, repo)
		return
	end
	local name = string.match(checkout, "([^/]+)$") or "target"
	local slug = string.gsub(string.lower(name), "[^%w]+", "-") :: string
	slug = string.gsub(string.gsub(slug, "^%-+", ""), "%-+$", "") :: string
	local id = options.id or slug
	local seatDir = `{checkout}/.limen`
	local targetFile, packDir = `{seatDir}/limen.json`, `{seatDir}/packs/{id}`
	if runtime.isFile(targetFile) or runtime.isDir(packDir) then
		fail({ `{targetFile} or {packDir} exists already; limen init drafts a new target only` }, id)
		return
	end
	local baseFile = `{absoluteRoot()}/packs/base/pack.json`
	if not runtime.isFile(baseFile) then
		fail({ `{baseFile} does not exist: a drafted pack extends base` }, id)
		return
	end
	local excludeRes = runtime.run("git", { "-C", checkout, "rev-parse", "--git-path", "info/exclude" })
	if not excludeRes.ok then
		fail({ `git rev-parse --git-path info/exclude in {checkout} failed: {(string.gsub(excludeRes.stderr, "%s+$", ""))}` }, id)
		return
	end
	local excludeFile = schema.locate.join(checkout, (string.gsub(excludeRes.stdout, "[\r\n]+$", "")))
	local base = runtime.jsonDecode(runtime.readFile(baseFile)) :: any

	-- Documentation is the writer's: docs/ and the Markdown at the top. The
	-- rest of the tree, each top-level folder and file, is the engineer's.
	local docs, code = {}, {}
	local seenTop: { [string]: boolean } = {}
	for _, path in tracked do
		local top = string.match(path, "^([^/]+)/")
		local entry = if top then `{top}/**` else path
		if not seenTop[entry] then
			seenTop[entry] = true
			local isDocs = (top == "docs") or (not top and string.match(path, "%.md$") ~= nil)
			table.insert(if isDocs then docs else code, entry)
		end
	end
	table.sort(docs)
	table.sort(code)

	-- Checks from the manifests at the top and one folder down.
	local setup, targetChecks = {}, {}
	local has: { [string]: boolean } = {}
	for _, path in tracked do
		has[path] = true
	end
	if has["rokit.toml"] then
		table.insert(setup, { cwd = ".", run = { "rokit", "install" } })
	end
	if has["Cargo.toml"] then
		table.insert(targetChecks, { id = "cargo-test", cwd = ".", run = { "cargo", "test" } })
	end
	for _, path in tracked do
		local dir = if path == "package.json" then "." else string.match(path, "^([^/]+)/package%.json$")
		if dir then
			local manager = if has[if dir == "." then "pnpm-lock.yaml" else `{dir}/pnpm-lock.yaml`] then "pnpm" else "npm"
			table.insert(setup, { cwd = dir, run = { manager, "install" } })
			local ok, manifest = pcall(runtime.jsonDecode, runtime.readFile(`{checkout}/{path}`))
			local scripts = if ok and typeof(manifest) == "table" then (manifest :: any).scripts else nil
			for _, script in { "test", "build", "lint" } do
				if typeof(scripts) == "table" and scripts[script] then
					local checkId = if dir == "." then script else `{string.gsub(dir, "[^%w]+", "-")}-{script}`
					table.insert(targetChecks, { id = checkId, cwd = dir, run = { manager, "run", script } })
				end
			end
		end
	end

	local found: { string } = {}
	for _, manifest in { "Cargo.toml", "rokit.toml" } do
		if has[manifest] then
			table.insert(found, manifest)
		end
	end
	for _, step in setup do
		if step.run[1] ~= "rokit" then
			table.insert(found, if step.cwd == "." then "package.json" else `{step.cwd}/package.json`)
		end
	end
	local target: { [string]: any } = {
		id = id,
		pack = `./packs/{id}`,
		integrate = "branch",
		review = {
			if #targetChecks > 0
				then `checks: drafted from {table.concat(found, ", ")}; check each command against how the project builds and tests`
				else `checks: none drafted, since no test or build command was found{if #found > 0 then " in " .. table.concat(found, ", ") else ""}; name the project's checks in checks`,
			"integrate: branch leaves each run's branch for a person to merge",
			"planning: the defaults, .artifacts with briefs and records inside it, which the project should ignore in git",
		},
	}
	if #setup > 0 then
		target.setup = setup
	end
	if #targetChecks > 0 then
		target.checks = targetChecks
	end
	local function role(roleId: string, owns: { string }): { [string]: any }
		local bound: { [string]: any } = { id = roleId }
		if #owns > 0 then
			bound.owns = { [id] = owns }
			bound.reads = { targets = { [id] = owns }, pack = runtime.jsonArray({}) }
		end
		return bound
	end
	local pack = {
		id = id,
		version = "0.1.0",
		extends = { `base@{base.version}` },
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
		review = {
			"roles/engineer.json: owns every top-level folder and file that is not documentation, drafted from the tracked tree",
			"roles/technical-writer.json: owns docs/ and the Markdown at the top, and reads only that; what it may not read is for a person to set in forbids",
			"roles: each takes its label, audience and everything else unset from base",
		},
	}
	workspace.makeDirs(runtime :: any, `{packDir}/roles`)
	runtime.writeFile(targetFile, pretty(runtime.jsonEncode(target)))
	runtime.writeFile(`{packDir}/pack.json`, pretty(runtime.jsonEncode(pack)))
	runtime.writeFile(`{packDir}/roles/engineer.json`, pretty(runtime.jsonEncode(role("engineer", code))))
	runtime.writeFile(`{packDir}/roles/technical-writer.json`, pretty(runtime.jsonEncode(role("technical-writer", docs))))
	local existingExclude = if runtime.isFile(excludeFile) then runtime.readFile(excludeFile) else ""
	if not hasLimenExclude(existingExclude) then
		workspace.makeDirs(runtime :: any, schema.locate.parentDir(excludeFile))
		local prefix = if existingExclude == "" or string.sub(existingExclude, -1) == "\n" then existingExclude else existingExclude .. "\n"
		runtime.writeFile(excludeFile, prefix .. ".limen/\n")
	end
	runtime.print(`drafted {targetFile} and {packDir}, from {#tracked} tracked file(s): {#code} entr(ies) for engineer, {#docs} for technical-writer, {#targetChecks} check(s)`)
	for _, item in target.review do
		runtime.print(`to review: target: {item}`)
	end
	for _, item in pack.review do
		runtime.print(`to review: pack: {item}`)
	end
end

-- A workflow named by id, run on a brief whose target's pack overrides it:
-- that override's file.
local function overrideFor(name: string, inputs: { [string]: string }): string?
	return lookup.override(absoluteRoot(), name, inputs)
end

-- A launcher by id, from the layers of the pack of the target a run's brief
-- is for, the person's layer among them.
local function launcherFor(id: string, inputs: { [string]: any }, pins: { [string]: any }?): (schema.Launcher?, string?, schema.FileOrigin?)
	return lookup.launcher(absoluteRoot(), id, inputs, pins)
end

-- The workflow a brief names.
local function workflowOf(file: string): string?
	local parsed = brief.parse(runtime.readFile(file))
	return if parsed then parsed.workflow else nil
end

local COMMANDS: workflowCommand.Options = { resolve = overrideFor, launcher = launcherFor, workflowOf = workflowOf, held = queue.held }

-- A target's setup and checks, run in a checkout of it such as a run's
-- worktree, with the target's environment. Never in the target's own
-- checkout, where someone works.
local function checksRun(subject: string)
	local dir = options.checkout
	if not dir then
		usage()
	end
	local file = schema.locate.target(cliRoot(), subject)
	local target, issues = schema.load.target(file)
	if not target then
		fail(issues, file)
	end
	local t = target :: schema.Target
	local setup = t.setup or {}
	local checks = t.checks or {}
	if #checks == 0 and #setup == 0 then
		fail({ `target {t.id} declares no setup or checks` }, t.id)
	end
	local at = workspace.normalize(if string.match(dir, "^%a:") or string.match(dir, "^/") then dir else `{runtime.cwd()}/{dir}`)
	if not runtime.isDir(at) then
		fail({ `{at} is not a directory` }, t.id)
	end
	local own = schema.locate.checkout(t, file, cliRoot())
	if string.lower(at) == string.lower(own) then
		fail({ `{at} is {t.id}'s own checkout: run the checks in a worktree of it, such as a run's` }, t.id)
	end
	local runOptions: steps.RunOptions = {
		env = workspace.envFor(t.env, at, {
			bin = t.bin,
			checkout = own,
			os = runtime.os,
			env = runtime.env,
		}),
	}
	local setupResults, setupFailed = steps.setup(runtime :: any, at, setup, runOptions)
	for _, step in setupResults do
		runtime.print(`setup {step.status}: {step.command}`)
		if step.output then
			runtime.print(step.output)
		end
	end
	if setupFailed then
		fail({ `setup: {setupFailed} failed in {at}` }, t.id)
	end
	local checkResults = steps.checks(runtime :: any, at, checks, runOptions)
	local failed: { string } = {}
	for _, item in checkResults do
		runtime.print(`{item.id} {item.status}: {item.command}`)
		if item.output then
			runtime.print(item.output)
		end
		if item.status == "failed" then
			table.insert(failed, item.id)
		end
	end
	if #failed > 0 then
		fail({ `{table.concat(failed, ", ")} failed in {at}` }, t.id)
	end
	runtime.print(`{t.id}: every check that ran passed in {at}`)
end

-- A brief checked against the target it is for, without starting a run: what
-- it pins, that its role can work there, that its base and workflow resolve,
-- and that each Done when command only judges the work. What a run would
-- also need, or would meet, is listed apart and does not fail the check.
local function briefCheck(file: string)
	local id = options.target
	if not id then
		usage()
	end
	if not runtime.isFile(file) then
		fail({ `{file} does not exist` }, file)
	end
	-- A relative path names a file below the working directory.
	file = absolute(file)
	local parsed, parseIssues = brief.parse(runtime.readFile(file))
	if not parsed then
		fail(parseIssues, file)
	end
	local b = parsed :: brief.Brief
	local own = absoluteRoot()
	local targetFile = schema.locate.target(cliRoot(), id)
	local here = if schema.locate.isSeat(targetFile)
		then own
		else (string.match(schema.locate.absolute(targetFile), "^(.*)/targets/[^/]+$") or own)
	local target, targetIssues = schema.load.target(targetFile)
	if not target then
		fail(targetIssues, targetFile)
	end
	local t = target :: schema.Target
	local issues: { string } = {}
	local lines: { string } = {}
	local ahead: { string } = {}
	if b.target ~= t.id then
		table.insert(issues, `brief.target: names {b.target}, not {t.id}`)
	end
	if t.integrate == "pull-request" then
		table.insert(issues, `{t.id} integrates by pull request, which no run does: publishing is the user's to allow`)
	end
	local checkout = schema.locate.checkout(t, targetFile, cliRoot())
	lines[1] = `front matter: {b.id}, as {b.role} in {t.id} from {b.base}, by the {b.workflow} workflow, within ${b.budget.usd}`
		.. (if b.budget.turns then ` and {b.budget.turns} turn(s)` else "")
	table.insert(lines, `title: {b.title}`)

	local loaded, packIssues = scope.packFor(t, nil, packOptions(targetFile))
	if not loaded then
		table.move(packIssues, 1, #packIssues, #issues + 1, issues)
	else
		local role: schema.Role? = nil
		for _, candidate in loaded.roles do
			if candidate.id == b.role then
				role = candidate
			end
		end
		if not role then
			table.insert(issues, `brief.role: {b.role} is not a role of {loaded.pack.id}`)
		elseif #(role.owns[t.id] or {}) == 0 then
			table.insert(issues, `brief.role: {b.role} owns nothing in {t.id}, so its work could change nothing`)
		else
			table.insert(lines, `role: {b.role} owns {#role.owns[t.id]} path pattern(s) in {t.id}`)
		end
	end

	local base = runtime.run("git", { "-C", checkout, "rev-parse", "--verify", "--quiet", `{b.base}^\{commit}` })
	if not base.ok then
		table.insert(issues, `brief.base: {b.base} is no commit in {t.id}'s checkout, {checkout}`)
	else
		table.insert(lines, `base: {b.base} is {string.sub(base.stdout, 1, 7)} in {checkout}`)
	end
	if t.fetch then
		table.insert(ahead, `a run fetches {b.base} from {t.fetch} and branches from that commit, not from the checkout's`)
	end

	local workflowFile = (loaded and loaded.workflows[b.workflow])
		or (if runtime.isFile(`{here}/workflows/{b.workflow}.json`) then `{here}/workflows/{b.workflow}.json` else `{own}/workflows/{b.workflow}.json`)
	if not runtime.isFile(workflowFile) then
		table.insert(issues, `brief.workflow: there is no workflow {b.workflow} in workflows/, and {t.pack} overrides none`)
	else
		local wf, wfIssues = workflow.load(workflowFile, implementations(), own)
		if not wf then
			for _, problem in wfIssues do
				table.insert(issues, `brief.workflow: {b.workflow}: {problem}`)
			end
		else
			table.insert(lines, `workflow: {wf.id}@{wf.version} validates`)
			local limit = wf.limits and wf.limits.usd
			if limit and b.budget.usd >= limit then
				table.insert(
					ahead,
					`the brief's budget, ${b.budget.usd}, is all of {wf.id}'s limit of ${limit} for the whole run, so a node after the one it budgets may be refused for want of budget`
				)
			end
		end
	end

	table.insert(lines, `allow: {#b.allow} command(s), none of which writes to git`)
	for index, command in b.commands do
		local trimmed = string.match(command, "^%s*(.-)%s*$") :: string
		if trimmed == "" then
			table.insert(issues, `Done when block {index} is empty, so it judges nothing`)
			continue
		end
		if brief.refuse(trimmed) then
			table.insert(issues, `Done when block {index} writes to git, and a Done when command only judges the work: {trimmed}`)
			continue
		end
		local before = if table.find(b.failToPass, index)
			then "fails before the change, passes after"
			elseif table.find(b.noWorse, index) then "no worse than the base, by the count its last line prints"
			else "passes before and after the change"
		table.insert(lines, `done when {index}, {before}: {trimmed}`)
		if not table.find(b.allow, trimmed) then
			table.insert(
				ahead,
				`Done when {index} is not in the brief's allow list, which the harness matches a command against exactly, so the session cannot run it to check its own work: {trimmed}`
			)
		end
	end

	local layout = planning.layout(t)
	local dirs = planning.briefs(checkout, layout)
	local at = string.lower(workspace.normalize(file))
	if at ~= string.lower(`{dirs.queued}/{b.id}.md`) and at ~= string.lower(`{dirs.active}/{b.id}.md`) then
		table.insert(ahead, `a run takes a brief from {dirs.queued}/ or {dirs.active}/, so move it to {dirs.queued}/{b.id}.md first`)
	end
	local recorded = planning.findRecord(runtime, checkout, layout, b.id)
	if recorded then
		table.insert(issues, `brief.id: {b.id} has a record already, at {recorded}; an id names one unit of work`)
	end

	if #issues > 0 then
		fail(issues, file)
	end
	runtime.print(`brief {b.id} checks against target {t.id}:`)
	for _, line in lines do
		runtime.print(`  {line}`)
	end
	for _, line in ahead do
		runtime.print(`before a run: {line}`)
	end
end

-- The person's layer, found once, for every pack this process composes.
schema.person.use(schema.person.locate())

local command = positional[1]
if runtime.args[1] == "run" then
	-- A harness session's child processes can keep the runtime from exiting
	-- by itself, so the run exits here either way.
	runtime.exit(workflowCommand.run(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), implementations(), COMMANDS))
elseif runtime.args[1] == "work" then
	runtime.exit(workflowCommand.work(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), implementations(), COMMANDS))
elseif runtime.args[1] == "queue" then
	-- Each run is `limen run` in a process of its own, from this script.
	local script = `{absoluteRoot()}/limen.luau`
	runtime.exit(queue.command(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), {
		child = function(args: { string }): (string, { string })
			local argv = { "run", script, "run" }
			table.move(args, 1, #args, #argv + 1, argv)
			return runtime.executable, argv
		end,
		workflowOf = workflowOf,
	}))
elseif runtime.args[1] == "runs" then
	runtime.exit(runs.command(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), { cliRoot = cliRoot() }))
elseif runtime.args[1] == "catalog" then
	runtime.exit(catalog.command(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), { cliRoot = cliRoot() }))
elseif runtime.args[1] == "docs" then
	runtime.exit(docs.command(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), { cliRoot = cliRoot() }))
elseif runtime.args[1] == "workspace" then
	runtime.exit(coordinate.workspaceCommand(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), { cliRoot = cliRoot() }))
elseif runtime.args[1] == "coordinate" then
	runtime.exit(coordinate.command(table.move(runtime.args, 2, #runtime.args, 1, {}), absoluteRoot(), { cliRoot = cliRoot() }))
elseif command == "commits" and positional[2] == "check" and #positional == 3 then
	commitsCheck(positional[3])
elseif command == "init" and #positional == 2 then
	init(positional[2])
elseif command == "install" and #positional == 2 then
	installPacks(positional[2])
elseif command == "validate" and #positional == 2 and options.pack == nil then
	local subject = positional[2]
	if runtime.isDir(subject) and not schema.locate.hasSeat(subject) then
		validatePack(subject)
	else
		validateTarget(subject)
	end
elseif command == "notes" and positional[2] == "for" and #positional == 4 then
	notesFor(positional[3], positional[4])
elseif command == "notes" and positional[2] == "check" and #positional == 3 then
	notesCheck(positional[3])
elseif command == "notes" and positional[2] == "baseline" and #positional == 3 then
	notesBaseline(positional[3])
elseif command == "brief" and positional[2] == "validate" and #positional == 3 then
	validateBrief(positional[3])
elseif command == "brief" and positional[2] == "check" and #positional == 3 then
	briefCheck(positional[3])
elseif command == "checks" and #positional == 2 then
	checksRun(positional[2])
elseif command == "scope" and positional[2] == "check" and #positional <= 3 then
	scopeCheck(positional[3])
else
	usage()
end
