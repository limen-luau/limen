--!strict
-- Every attempt in a silo sees the work so far, and only the work:
--
--   * a new file created by attempt 1 appears in attempt 2's silo with
--     attempt 1's contents, while a new file the role may not read stays out;
--   * renaming that file on attempt 2 removes the old name from the worktree,
--     leaving only the new name;
--   * a new file the worktree's git ignores stays behind in the silo and is
--     named in the node's details, even when the role cannot read .gitignore,
--     while setup outputs stay excluded as before.
--
-- Run from tests/run or tests/only attempts-see-the-work.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()
type Fixture = fixtures.Fixture

local git = fixtures.git

local WITHOUT = {
	"comments",
	"plan",
	"condense",
	"clearance",
	"anchors",
	"document",
	"document-paths",
	"document-plan",
	"commit-docs",
	"commit-rules",
}

local function registry(): workflow.Implementations
	local implementations = workflow.implementations()
	work.register(implementations)
	return implementations
end

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function normalize(text: string): string
	return (string.gsub(text, "\r\n", "\n"))
end

local function briefText(done: { string }): string
	local blocks = {}
	for _, cmd in done do
		table.insert(blocks, "```sh fail-to-pass\n" .. cmd .. "\n```")
	end
	return table.concat({
		"---",
		"id: say-hello",
		"target: example",
		"role: engineer",
		"base: main",
		"workflow: sprint",
		'budget: { "usd": 1, "turns": 20 }',
		'allow: ["lune run build.luau"]',
		"---",
		"",
		"# Update the example",
		"",
		"## Read",
		"",
		"`src/hello.txt`.",
		"",
		"## Scope",
		"",
		"Make the requested changes under `src/`.",
		"",
		"## Deferred",
		"",
		"Everything in `docs/`.",
		"",
		"## Traps",
		"",
		"None.",
		"",
		"## Done when",
		"",
		table.concat(blocks, "\n\n"),
		"",
		"## Flag",
		"",
		"",
	}, "\n")
end

-- Fixture whose engineer works in a silo: a keeper owns .gitignore, secret.txt
-- and secrets/**, so the silo does not hold the target's .gitignore.
local function makeFixture(): Fixture
	local f = fixtures.new(nil, {
		setup = { { cwd = ".", run = { "sh", "-c", "printf ready > src/.setup-mark" } } },
	})
	local pack = `{f.root}/packs/example`
	runtime.writeFile(
		`{pack}/roles/keeper.json`,
		runtime.jsonEncode({
			id = "keeper",
			label = "Keeper",
			audience = "The people who keep the example's private files",
			owns = { example = { ".gitignore", "secret.txt", "secrets/**" } },
			reads = { targets = { example = { ".gitignore", "secret.txt", "secrets/**" } }, pack = { "roles/keeper.json" } },
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
	)
	local packData = runtime.jsonDecode(runtime.readFile(`{pack}/pack.json`)) :: any
	table.insert(packData.roles, "roles/keeper.json")
	runtime.writeFile(`{pack}/pack.json`, runtime.jsonEncode(packData))
	runtime.writeFile(`{f.repo}/.gitignore`, "src/.setup-mark\n*.tmp\nignored-dir/\n")
	runtime.writeFile(`{f.repo}/secret.txt`, "kept-away-from-silos\n")
	git(f.repo, { "add", "." })
	git(f.repo, { "commit", "-q", "-m", "chore: add secret and ignore rules" })
	return f
end

local function start(f: Fixture, retries: number, implementations: workflow.Implementations): string
	local file = `{f.base}/silo-attempts.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			extends = fixtures.SPRINT,
			remove = WITHOUT,
			patch = {
				implement = { retries = retries, checks = { "commands", "ownership", "paths" } },
				commit = { next = "review" },
			},
		})
	)
	local created = workflow.create({
		file = file,
		root = f.root,
		runs = `{f.base}/runs`,
		inputs = { brief = f.brief },
		policy = "interactive",
		implementations = implementations,
	})
	workflow.resume({ dir = created.dir, implementations = implementations })
	return created.dir
end

local function visit(view: workflow.View, id: string): workflow.NodeRecord?
	local found = nil
	for _, entry in view.records do
		if entry.id == id and not entry.asCheck then
			found = entry
		end
	end
	return found
end

local function writePlan(at: string, message: string, files: { string })
	workspace.makeDirs(runtime :: any, `{at}/.limen/local/run`)
	runtime.writeFile(
		`{at}/.limen/local/run/commits.json`,
		runtime.jsonEncode({
			commits = { { message = message, files = files } },
		})
	)
end

local function cleanup(fs: { Fixture })
	for _, f in fs do
		for _, id in if runtime.isDir(`{f.base}/runs`) then runtime.listDir(`{f.base}/runs`) else {} do
			if runtime.isFile(`{f.base}/runs/{id}/run.json`) then
				local view = workflow.read(`{f.base}/runs/{id}`)
				local worktree = view.checkpoint.state.worktree
				if worktree then
					pcall(workspace.removeWorktree, runtime :: any, worktree, true)
				end
				local temp = `{runtime.tempDir()}/limen/{view.run.id}`
				if runtime.isDir(temp) then
					pcall(workspace.remove, runtime, temp)
				end
			end
		end
		workspace.remove(runtime, f.base)
	end
end

return function(report: Report)
	local implementations = registry()
	local made: { Fixture } = {}

	-- 1 & 2: Attempt 1 creates a new file and fails a check; attempt 2's silo
	-- holds it (and excludes an unreadable new file), then renames it so the
	-- worktree holds only the new name.
	local f = makeFixture()
	table.insert(made, f)
	runtime.writeFile(
		f.brief,
		briefText({
			'test -f src/final.txt && test "$(tr -d "\\r\\n" < src/final.txt)" = "draft from attempt 1 - finalized" && test ! -f src/draft.txt',
		})
	)
	local dir = start(f, 1, implementations)
	local view1 = workflow.read(dir)
	local wt1 = view1.checkpoint.state.worktree
	local at1 = if view1.awaiting then (view1.awaiting :: any).workspace :: string else ""
	if at1 == "" then
		local last = view1.records[#view1.records]
		report(false, "the run reaches implement attempt 1 in a silo", if last then `{last.id}: {last.summary}` else view1.checkpoint.status)
		cleanup(made)
		return
	end

	-- Attempt 1 writes a new owned file and leaves the Done when command failing.
	runtime.writeFile(`{at1}/src/draft.txt`, "draft from attempt 1\n")
	-- Also place a new unreadable file in the worktree so attempt 2's silo must filter it out.
	workspace.makeDirs(runtime :: any, `{wt1.dir}/secrets`)
	runtime.writeFile(`{wt1.dir}/secrets/hidden.txt`, "do-not-leak\n")
	writePlan(at1, "feat: add draft", { "src/draft.txt" })
	workflow.resume({ dir = dir, closing = { by = "client" }, implementations = implementations })

	local view2 = workflow.read(dir)
	local awaiting2 = view2.awaiting :: any
	local at2 = if awaiting2 then awaiting2.workspace :: string else ""
	local packet2 = if runtime.isFile(`{dir}/packets/implement-2.json`)
		then runtime.jsonDecode(runtime.readFile(`{dir}/packets/implement-2.json`)) :: any
		else {}
	local draftInSilo2 = at2 ~= "" and runtime.isFile(`{at2}/src/draft.txt`)
	local draftText = if draftInSilo2 then normalize(runtime.readFile(`{at2}/src/draft.txt`)) else ""
	local hiddenLeaked = at2 ~= "" and runtime.isFile(`{at2}/secrets/hidden.txt`)
	report(
		awaiting2 ~= nil
			and awaiting2.node == "implement"
			and awaiting2.attempt == 2
			and draftInSilo2
			and draftText == "draft from attempt 1\n"
			and table.find(packet2.materialized or {}, "src/draft.txt") ~= nil
			and not hiddenLeaked
			and table.find(packet2.materialized or {}, "secrets/hidden.txt") == nil,
		"attempt 2's silo holds attempt 1's new file with its contents and excludes a new file the role may not read",
		`attempt={tostring(awaiting2 and awaiting2.attempt)}, draft={tostring(draftInSilo2)} ({trim(draftText)}), hiddenLeaked={tostring(hiddenLeaked)}`
	)

	-- Remove the test-injected unreadable file before attempt 2 closes so ownership judges only the client.
	if runtime.isFile(`{wt1.dir}/secrets/hidden.txt`) then
		runtime.removeFile(`{wt1.dir}/secrets/hidden.txt`)
	end

	-- Attempt 2 renames src/draft.txt -> src/final.txt.
	if at2 ~= "" then
		local carried = trim(runtime.readFile(`{at2}/src/draft.txt`))
		runtime.writeFile(`{at2}/src/final.txt`, `{carried} - finalized\n`)
		runtime.removeFile(`{at2}/src/draft.txt`)
		writePlan(at2, "feat: finalize the new file", { "src/final.txt" })
		workflow.resume({ dir = dir, closing = { by = "client" }, implementations = implementations })
	end
	local afterRename = workflow.read(dir)
	local implRename = visit(afterRename, "implement")
	local commitRename = visit(afterRename, "commit")
	local wtHasDraft = runtime.isFile(`{wt1.dir}/src/draft.txt`)
	local wtHasFinal = runtime.isFile(`{wt1.dir}/src/final.txt`)
	local wtFinalText = if wtHasFinal then normalize(runtime.readFile(`{wt1.dir}/src/final.txt`)) else ""
	report(
		implRename ~= nil
			and implRename.status == "passed"
			and commitRename ~= nil
			and commitRename.status == "passed"
			and not wtHasDraft
			and wtHasFinal
			and wtFinalText == "draft from attempt 1 - finalized\n",
		"renaming the file on attempt 2 leaves the worktree with only the new name",
		`implement={implRename and implRename.status or "none"}, commit={commitRename and commitRename.status or "none"}, hasDraft={wtHasDraft}, hasFinal={wtHasFinal}`
	)

	-- 3: Ignored files written in the silo stay behind and are named in the
	-- node's details, even when .gitignore is absent from the silo; setup
	-- outputs stay as they are today.
	local g = makeFixture()
	table.insert(made, g)
	runtime.writeFile(g.brief, briefText({ 'test "$(tr -d "\\r\\n" < src/hello.txt)" = "hello, world"' }))
	local gDir = start(g, 0, implementations)
	local gView = workflow.read(gDir)
	local gWt = gView.checkpoint.state.worktree
	local gAt = (gView.awaiting :: any).workspace :: string

	local noGitignoreInSilo = not runtime.isFile(`{gAt}/.gitignore`)
	local hasSetupOutput = runtime.isFile(`{gAt}/src/.setup-mark`)
	runtime.writeFile(`{gAt}/src/hello.txt`, "hello, world\n")
	runtime.writeFile(`{gAt}/src/scratch.tmp`, "temporary output\n")
	workspace.makeDirs(runtime :: any, `{gAt}/ignored-dir`)
	runtime.writeFile(`{gAt}/ignored-dir/cache.txt`, "cached\n")
	writePlan(gAt, "feat: greet the world", { "src/hello.txt" })
	workflow.resume({ dir = gDir, closing = { by = "client" }, implementations = implementations })

	local gAfter = workflow.read(gDir)
	local gImpl = visit(gAfter, "implement")
	local gDetails: any = (gImpl and gImpl.details) or {}
	local gIgnored: { string } = gDetails.ignored or {}
	report(
		noGitignoreInSilo
			and hasSetupOutput
			and gImpl ~= nil
			and gImpl.status == "passed"
			and not runtime.isFile(`{gWt.dir}/src/scratch.tmp`)
			and not runtime.isFile(`{gWt.dir}/ignored-dir/cache.txt`)
			and runtime.isFile(`{gWt.dir}/src/hello.txt`)
			and table.find(gIgnored, "src/scratch.tmp") ~= nil
			and table.find(gIgnored, "ignored-dir/cache.txt") ~= nil
			and table.find(gIgnored, "src/.setup-mark") == nil,
		"a client that writes files the target's .gitignore ignores leaves the worktree without them, names them in details, and keeps setup outputs unchanged",
		`status={gImpl and gImpl.status or "none"}, ignored={table.concat(gIgnored, ", ")}, noGitignoreInSilo={noGitignoreInSilo}`
	)

	-- 4: When a gate fails or an unowned file is refused, ignored files are
	-- still left behind and named in the node's details beside what was refused.
	local h = makeFixture()
	table.insert(made, h)
	runtime.writeFile(h.brief, briefText({ 'test "$(tr -d "\\r\\n" < src/hello.txt)" = "hello, world"' }))
	local hDir = start(h, 0, implementations)
	local hView = workflow.read(hDir)
	local hWt = hView.checkpoint.state.worktree
	local hAt = (hView.awaiting :: any).workspace :: string

	runtime.writeFile(`{hAt}/src/hello.txt`, "hello, world\n")
	runtime.writeFile(`{hAt}/src/leftover.tmp`, "ignored artifact\n")
	runtime.writeFile(`{hAt}/CHANGES.md`, "unowned file\n")
	writePlan(hAt, "feat: greet the world", { "src/hello.txt" })
	workflow.resume({ dir = hDir, closing = { by = "client" }, implementations = implementations })

	local hAfter = workflow.read(hDir)
	local hImpl = visit(hAfter, "implement")
	local hDetails: any = (hImpl and hImpl.details) or {}
	local hIgnored: { string } = hDetails.ignored or {}
	local hRefused: { string } = hDetails.refused or {}
	report(
		hImpl ~= nil
			and hImpl.status == "failed"
			and not runtime.isFile(`{hWt.dir}/src/leftover.tmp`)
			and not runtime.isFile(`{hWt.dir}/CHANGES.md`)
			and table.find(hIgnored, "src/leftover.tmp") ~= nil
			and table.find(hRefused, "CHANGES.md") ~= nil,
		"ignored files are named in the node's details beside refused files and neither reaches the worktree",
		`status={hImpl and hImpl.status or "none"}, ignored={table.concat(hIgnored, ", ")}, refused={table.concat(hRefused, ", ")}`
	)

	cleanup(made)
end
