--!strict
-- Notes and the comments gate, without a session: a note parses and its
-- anchors resolve, by path, glob and symbol in Rust and Luau; an anchor that
-- names nothing, a symbol renamed among them, fails `limen notes check`; a
-- session's packet holds the notes on the files its role may read; and the
-- comments gate fails on what a diff adds, never on what was there. Run from
-- tests/run.

local comments = require("@notes/comments")
local notes = require("@notes")
local runtime = require("@runtime")
local schema = require("@schema")
local snapshot = require("@workflow/snapshot")
local work = require("@work")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	runtime.makeDir(dir)
	return dir
end

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function copyTree(from: string, to: string)
	workspace.makeDirs(runtime :: any, to)
	for _, name in runtime.listDir(from) do
		if runtime.isDir(`{from}/{name}`) then
			copyTree(`{from}/{name}`, `{to}/{name}`)
		else
			runtime.writeFile(`{to}/{name}`, runtime.readFile(`{from}/{name}`))
		end
	end
end

local RUST = [[
//! The example's library.

/// What the example holds.
pub struct HostState {
    pub value: u32,
}

impl HostState {
    pub fn greet(&self) -> String {
        "hello".to_string() // "https://not.a.comment"
    }
}

pub(crate) const LIMIT: u32 = 6;
/* A block comment
   on two lines */
fn private_helper() {}
]]

local LUAU = [==[
--!strict
-- The example's module.
local module = {}

local LIMIT = 6

local function helper(): number
	return LIMIT
end

function module.greet(): string
	return "hello -- not a comment"
end

--[[ A block comment
on two lines ]]
export type Greeting = string

return module
]==]

return function(report: Report)
	-- Parsing: the block list and the inline list; no anchors, no note.
	local parsed = notes.parse("---\nanchors:\n  - src/lib.rs#HostState\n  - \"docs/**\"\n---\n\nWhy it is so.\n", "why")
	report(parsed ~= nil and #(parsed :: any).anchors == 2 and (parsed :: any).body == "Why it is so.", "a note parses its anchors as a list and keeps its body", if parsed then table.concat(parsed.anchors, ", ") else "none")
	local inline = notes.parse("---\nanchors: [src/a.rs, src/b.rs]\n---\nText.\n", "inline")
	report(inline ~= nil and #(inline :: any).anchors == 2, "a note's anchors may be an inline list", if inline then table.concat(inline.anchors, ", ") else "none")
	local _, empty = notes.parse("---\ntitle: nothing\n---\nText.\n", "empty")
	report(#empty > 0, "a note that anchors nothing fails, saying so", table.concat(empty, "; "))

	-- Symbols, by each language's declarations, never by a comment's mention.
	local symbols = {
		{ "src/lib.rs", RUST, "HostState", 4 },
		{ "src/lib.rs", RUST, "greet", 9 },
		{ "src/lib.rs", RUST, "LIMIT", 14 },
		{ "src/lib.rs", RUST, "private_helper", 17 },
		{ "src/lib.luau", LUAU, "LIMIT", 5 },
		{ "src/lib.luau", LUAU, "helper", 7 },
		{ "src/lib.luau", LUAU, "greet", 11 },
		{ "src/lib.luau", LUAU, "Greeting", 17 },
	}
	for _, case in symbols do
		local line = notes.symbol(case[1] :: string, case[2] :: string, case[3] :: string)
		report(line == case[4], `{case[3]} in {case[1]} is found on its declaration's line`, `line {tostring(line)}, expected {case[4]}`)
	end
	report(notes.symbol("src/lib.rs", RUST, "Missing") == nil, "a symbol not declared is not found", "nil")
	report(notes.symbol("src/lib.rs", "// HostState is mentioned here only\n", "HostState") == nil, "a comment that names a symbol does not declare it", "nil")

	-- Which notes a file gets: by path, by glob, by symbol when the file declares it.
	local all: { notes.Note } = {
		{ id = "by-path", anchors = { "src/lib.rs" }, body = "path" },
		{ id = "by-glob", anchors = { "src/**/*.rs" }, body = "glob" },
		{ id = "by-symbol", anchors = { "src/lib.rs#HostState" }, body = "symbol" },
		{ id = "elsewhere", anchors = { "docs/guide.md" }, body = "elsewhere" },
	}
	local found = notes.forFile(all, "src/lib.rs", RUST)
	local ids = {}
	for _, match in found do
		table.insert(ids, `{match.note.id}@{match.anchor}`)
	end
	report(table.concat(ids, " ") == "by-path@src/lib.rs by-glob@src/**/*.rs by-symbol@src/lib.rs#HostState", "a file gets each note anchored to it, by path, glob or symbol, naming the anchor", table.concat(ids, " "))
	local renamed = notes.forFile(all, "src/lib.rs", (string.gsub(RUST, "HostState", "AppState")))
	report(#renamed == 2, "a note anchored to a symbol the file no longer declares does not arrive", `{#renamed} note(s)`)

	-- Resolving anchors partitions resolving anchors from dropped ones with reasons.
	local resolved = notes.resolveAnchors(
		{ "src/lib.rs", "src/**/*.luau", "src/lib.rs#HostState", "docs import", "src/*.rs#HostState", "src/lib.rs#Missing" },
		{ "src/lib.rs", "src/lib.luau" },
		function(path: string): string
			return if path == "src/lib.rs" then RUST else LUAU
		end
	)
	local dropText = {}
	for _, item in resolved.dropped do
		table.insert(dropText, `{item.anchor}:{item.reason}`)
	end
	report(
		table.concat(resolved.kept, ",") == "src/lib.rs,src/**/*.luau,src/lib.rs#HostState"
			and #resolved.dropped == 3
			and resolved.dropped[1].anchor == "docs import"
			and resolved.dropped[1].reason == "names no file"
			and resolved.dropped[2].anchor == "src/*.rs#HostState"
			and resolved.dropped[2].reason == "names a symbol in a glob; name one file"
			and resolved.dropped[3].anchor == "src/lib.rs#Missing"
			and resolved.dropped[3].reason == "src/lib.rs declares no Missing",
		"notes.resolveAnchors keeps resolving anchors and lists dropped anchors with reasons",
		`kept={table.concat(resolved.kept, ",")}; dropped={table.concat(dropText, "; ")}`
	)

	-- Comments: lines, blocks and references, outside strings.
	local rust = comments.lines("src/lib.rs", RUST)
	local rustLines = {}
	for _, entry in rust do
		table.insert(rustLines, entry.line)
	end
	report(table.concat(rustLines, ",") == "1,3,10,15,16", "Rust comments are found: //!, ///, a trailing //, and /* */ over lines; a // in a string is not one", table.concat(rustLines, ","))
	local luau = comments.lines("src/lib.luau", LUAU)
	local luauLines = {}
	for _, entry in luau do
		table.insert(luauLines, entry.line)
	end
	report(table.concat(luauLines, ",") == "2,15,16", "Luau comments are found: --, and --[[ ]] over lines; --!strict and a -- in a string are not comments", table.concat(luauLines, ","))
	local sizes = comments.blocks(comments.lines("a.rs", "// one\n// two\n\n// three\nfn x() {}\n// four\n"))
	report(sizes[1] == 2 and sizes[2] == 1 and sizes[3] == 1, "comment lines in a row are one block, and code or a blank line ends it", runtime.jsonEncode(sizes))
	local kinds = {}
	for _, entry in comments.lines("a.rs", "fn w() {}\n//! crate\n/// item\n// why\n//// rule\n/** doc */\n/* why */\n/*! inner */\nfn x() {}\n") do
		table.insert(kinds, `{entry.line}:{entry.kind}`)
	end
	for _, entry in comments.lines("a.luau", "local w = 0\n--- doc\n-- why\n---- rule\n--[[ why ]]\nlocal x = 1\n") do
		table.insert(kinds, `luau {entry.line}:{entry.kind}`)
	end
	report(
		table.concat(kinds, " ")
			== "2:doc 3:doc 4:implementation 5:implementation 6:doc 7:implementation 8:doc luau 2:doc luau 3:implementation luau 4:implementation luau 5:implementation",
		"each comment line after code has its kind: //!, ///, /** */ and /*! */ in Rust and --- in Luau are doc; //, ////, /* */, --, ---- and --[[ ]] are implementation",
		table.concat(kinds, " ")
	)
	-- A file's opening block is module documentation, whatever its markers.
	local opening = {}
	for _, entry in comments.lines("b.luau", "--!strict\n-- What this module is.\n--- And its API.\n\n-- After a gap.\nlocal x = 1 -- trailing\n-- After code.\n") do
		table.insert(opening, `{entry.line}:{entry.kind}:{entry.block}`)
	end
	for _, entry in comments.lines("b.rs", "\n/* A crate\n   over lines */\nuse std::fs;\n") do
		table.insert(opening, `rust {entry.line}:{entry.kind}:{entry.block}`)
	end
	for _, entry in comments.lines("c.luau", "#!/usr/bin/env lune\n-- A script.\nprint(1)\n") do
		table.insert(opening, `script {entry.line}:{entry.kind}`)
	end
	report(
		table.concat(opening, " ")
			== "2:module:1 3:module:1 5:implementation:2 6:implementation:2 7:implementation:2 rust 2:module:1 rust 3:module:1 script 2:module",
		"a file's opening comment lines, before any code and up to the first gap, are one block of module documentation; a shebang and --!strict are skipped",
		table.concat(opening, " ")
	)
	local refs = comments.references("Done in milestone 6, sprint 2, step F and ADR-012; a milestone is not a number.")
	report(table.concat(refs, "; ") == "milestone 6; sprint 2; step F; ADR-012", "a milestone, sprint, step and ADR reference are each found", table.concat(refs, "; "))

	-- A fixture target with notes, its repository, and a worktree of it.
	local base = scratch("notes")
	local root, repo = `{base}/context`, `{base}/example`
	workspace.makeDirs(runtime :: any, `{root}/targets`)
	copyTree(`{ROOT}/tests/fixtures/sprint/pack`, `{root}/packs/example`)
	copyTree(`{ROOT}/tests/fixtures/valid/layered-pack`, `{root}/packs/layered`)
	copyTree(`{ROOT}/packs/base`, `{root}/packs/base`)
	copyTree(`{ROOT}/schemas`, `{root}/schemas`)
	runtime.writeFile(`{root}/targets/example.json`, runtime.jsonEncode({ id = "example", path = "../example", pack = "example@0.1.0", worktrees = "../{id}-runs" }))
	runtime.writeFile(`{root}/targets/layered.json`, runtime.jsonEncode({ id = "layered", path = "../example", pack = "layered@0.1.0", worktrees = "../{id}-runs" }))
	workspace.makeDirs(runtime :: any, `{repo}/src`)
	workspace.makeDirs(runtime :: any, `{repo}/docs`)
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })
	-- What is already there: a reference and a long block after code, which no gate judges.
	runtime.writeFile(`{repo}/src/lib.rs`, RUST .. "// Part of milestone 6.\n" .. string.rep("// An old reason, one of seven lines.\n", 7) .. "fn old() {}\n")
	runtime.writeFile(`{repo}/src/lib.luau`, LUAU .. "-- ADR-012 says so.\n")
	runtime.writeFile(`{repo}/docs/guide.md`, "# Guide\n")
	workspace.makeDirs(runtime :: any, `{repo}/secrets`)
	runtime.writeFile(`{repo}/secrets/key.txt`, "not for anyone\n")
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add the example" })
	local notesDir = `{repo}/.artifacts/notes`
	workspace.makeDirs(runtime :: any, notesDir)
	runtime.writeFile(`{notesDir}/host-state.md`, "---\nanchors:\n  - src/lib.rs#HostState\n---\n\nThe state is held here so every capability shares it. NOTE-CANARY-4b1\n")
	runtime.writeFile(`{notesDir}/guide.md`, "---\nanchors:\n  - docs/guide.md\n---\n\nThe guide is for learners. NOTE-ELSEWHERE-9c2\n")

	-- limen notes check: every anchor names something, until a symbol is renamed.
	local function check(): runtime.RunResult
		return runtime.run(runtime.executable, { "run", "limen.luau", "notes", "check", `{root}/targets/example.json` })
	end
	local fine = check()
	report(fine.ok, "limen notes check passes when every anchor names something", (string.gsub(fine.stdout .. fine.stderr, "%s+$", "")))
	runtime.writeFile(`{repo}/src/lib.rs`, (string.gsub(runtime.readFile(`{repo}/src/lib.rs`), "HostState", "AppState")))
	local dangling = check()
	report(not dangling.ok and string.find(dangling.stdout, "declares no HostState", 1, true) ~= nil, "limen notes check fails on an anchor whose symbol was renamed, naming it", (string.gsub(dangling.stdout, "%s+$", "")))
	git(repo, { "checkout", "--quiet", "--", "src/lib.rs" })
	runtime.writeFile(`{notesDir}/gone.md`, "---\nanchors:\n  - src/gone.rs\n---\n\nAbout a file that is not there.\n")
	local missing = check()
	report(not missing.ok and string.find(missing.stdout, "src/gone.rs names no file", 1, true) ~= nil, "limen notes check fails on an anchor naming no file", (string.gsub(missing.stdout, "%s+$", "")))
	runtime.removeFile(`{notesDir}/gone.md`)

	-- limen notes baseline: doc comments, module documentation and implementation comments reported apart.
	local baseline = runtime.run(runtime.executable, { "run", "limen.luau", "notes", "baseline", `{root}/targets/example.json` }, { env = { LIMEN_PERSON = `{ROOT}/examples/person` } })
	local unlimitedBaseline = runtime.run(runtime.executable, { "run", "limen.luau", "notes", "baseline", `{root}/targets/example.json` }, { env = { LIMEN_PERSON = "" } })
	report(
		unlimitedBaseline.ok and string.find(unlimitedBaseline.stdout, "implementation comments: %d+ block%(s%); no limit;") ~= nil,
		"without a layer that sets one, limen notes baseline reports no limit on implementation comments",
		(string.gsub(unlimitedBaseline.stdout .. unlimitedBaseline.stderr, "%s+$", ""))
	)
	local implementationLine = string.match(baseline.stdout, "implementation comments: [^\r\n]*") or ""
	report(
		baseline.ok
			and string.find(baseline.stdout, "2 in implementation comments", 1, true) ~= nil
			and string.find(baseline.stdout, "doc comments: %d+ block%(s%); no limit") ~= nil
			and string.find(baseline.stdout, "module documentation: 2 block(s); no limit", 1, true) ~= nil
			and string.find(implementationLine, "longer than the limit of 6 line(s): 1;", 1, true) ~= nil,
		"limen notes baseline reports doc comments, module documentation and implementation comments apart, the person's limit applying to implementation comments alone",
		(string.gsub(baseline.stdout .. baseline.stderr, "%s+$", ""))
	)

	-- A client's packet holds the notes on the files its role may read: one
	-- anchored to a symbol of such a file, and none anchored to a file it may
	-- not read.
	runtime.writeFile(`{notesDir}/readme.md`, "---\nanchors:\n  - secrets/key.txt\n---\n\nThe key is never read. NOTE-UNREAD-3a8\n")
	local registry = workflow.implementations()
	work.register(registry)
	workflow.register(registry, "deterministic", "stand-in-brief", function(ctx: workflow.DeterministicContext): workflow.Result
		ctx.state.brief = { target = "example", base = "main", task = "Read src/lib.rs.", allow = {} }
		return { ok = true, summary = "briefed" }
	end)
	local file = `{base}/notes-run.json`
	runtime.writeFile(
		file,
		runtime.jsonEncode({
			id = "notes-test",
			version = "0.1.0",
			inputs = { model = "string" },
			start = "brief",
			nodes = {
				{ id = "brief", kind = "deterministic", run = "stand-in-brief", next = "worktree" },
				{ id = "worktree", kind = "deterministic", run = "worktree", next = "implement" },
				{ id = "implement", kind = "agent", run = "session", role = "engineer", profile = "write", budget = { usd = 0.1, turns = 5 } },
			},
		})
	)
	local created = workflow.create({ file = file, root = root, runs = `{base}/runs`, inputs = { model = "none" }, implementations = registry })
	local view = workflow.resume({ dir = created.dir, implementations = registry }) :: workflow.View
	local packet = workflow.packet(created.dir, registry) or ""
	report(
		view.checkpoint.status == "awaiting"
			and string.find(packet, "NOTE-CANARY-4b1", 1, true) ~= nil
			and string.find(packet, "Anchored to `src/lib.rs#HostState`", 1, true) ~= nil
			and string.find(packet, "NOTE-ELSEWHERE-9c2", 1, true) ~= nil,
		"the packet holds the note anchored to a symbol of a file the role may read, naming its anchor, and the note on another file it may read",
		string.match(packet, "## Notes on the files you may read[^#]*") or "no notes"
	)
	report(string.find(packet, "NOTE-UNREAD-3a8", 1, true) == nil, "and not the note on a file the role may not read", "NOTE-UNREAD-3a8 is absent")
	local notesFor = string.match(packet, "%- `([^`]+ notes for [^`]+)`") or ""
	local printed = runtime.run("sh", { "-c", (string.gsub(notesFor, "<path>", "src/lib.rs")) }).stdout
	report(
		string.find(printed, "NOTE-CANARY-4b1", 1, true) ~= nil,
		"the notes command the packet names prints the note on a file, given its path",
		string.sub(printed, 1, 120)
	)
	runtime.removeFile(`{notesDir}/readme.md`)
	local worktree = view.checkpoint.state.worktree
	report(worktree ~= nil and git(worktree.dir, { "status", "--short" }).stdout == "", "the worktree shows nothing in git status while a client works it", if worktree then git(worktree.dir, { "status", "--short" }).stdout else "no worktree")

	-- The comments plug: what the diff adds, never what was there.
	local wt = worktree
	-- Runs plugs/comments.luau against a snapshot written outside the worktree,
	-- on the example fixture target or the layered fixture target, with the
	-- example person's layer composed or with none.
	local PERSON = `{ROOT}/examples/person`
	local plugRuns = 0
	local function gate(person: boolean?, layered: boolean?): workflow.Result
		plugRuns += 1
		local before = schema.person.chosen()
		schema.person.use(if person then PERSON else nil)
		local runDir = `{base}/runs/comments-test`
		workspace.makeDirs(runtime :: any, runDir)
		local snapPath = snapshot.write({
			run = {
				id = "comments-test",
				root = root,
				dir = runDir,
				pins = {},
				inputs = {},
				workflow = { id = "comments-test", version = "0.1.0", start = "comments", nodes = {} },
			} :: any,
			node = { id = "comments", kind = "gate" } :: any,
			attempt = plugRuns,
			state = { worktree = wt, brief = { target = if layered then "layered" else "example" } },
			sharedState = { worktree = wt, brief = { target = if layered then "layered" else "example" } },
			handoffs = {},
			checkpointHandoffs = {},
		})
		schema.person.use(before)
		local res = runtime.run(runtime.executable, { "run", `{ROOT}/plugs/comments.luau`, snapPath }, { cwd = wt.dir })
		local normalized = string.gsub(res.stdout, "\r\n", "\n")
		local first = string.match(normalized, "^([^\n]*)") or ""
		local rest = string.match(normalized, "^[^\n]*\n(.*)$") or ""
		local findings = {}
		for line in string.gmatch(rest .. "\n", "([^\n]*)\n") do
			if string.match(line, "%S") ~= nil then
				table.insert(findings, line)
			end
		end
		if res.code == 0 then
			return { ok = true, summary = first }
		elseif res.code == 1 then
			return { ok = false, summary = first, details = { found = findings }, feedback = findings }
		end
		return { ok = false, summary = "the check could not run", feedback = { res.stderr } }
	end
	local function reset()
		git(wt.dir, { "checkout", "--quiet", "--", "." })
		git(wt.dir, { "clean", "-q", "-f", "--", "src" })
	end
	local function checkDirect(path: string, text: string, added: { [number]: boolean }?, maxLines: number?): workflow.Result
		local linesMap: { [number]: boolean } = added or {}
		if not added then
			local count = 0
			for _ in string.gmatch(text .. "\n", "([^\n]*)\n") do
				count += 1
				linesMap[count] = true
			end
		end
		local found = comments.findings(path, text, linesMap, maxLines, {})
		if #found > 0 then
			return { ok = false, summary = `{#found} added comment(s) to change: {found[1]}`, details = { found = found }, feedback = found }
		end
		return { ok = true, summary = "clean" }
	end
	local untouched = gate()
	report(untouched.ok, "the comments gate passes when no comment changed", untouched.summary)
	-- Code added to both files, their old comments left as they were.
	local rsText = runtime.readFile(`{wt.dir}/src/lib.rs`) .. "fn extra() {}\n"
	local luauText = runtime.readFile(`{wt.dir}/src/lib.luau`) .. "local extra = 1\n"
	local rsLine = select(2, string.gsub(rsText, "\n", "\n"))
	local luauLine = select(2, string.gsub(luauText, "\n", "\n"))
	local unchangedRs = checkDirect("src/lib.rs", rsText, { [rsLine] = true }, 6)
	local unchangedLuau = checkDirect("src/lib.luau", luauText, { [luauLine] = true }, 6)
	report(unchangedRs.ok and unchangedLuau.ok, "the comments gate passes on a milestone, an ADR and a 7-line block left unchanged in files the diff changes", unchangedRs.summary)
	local milestoneText = runtime.readFile(`{wt.dir}/src/lib.rs`) .. "// milestone 6\nfn added() {}\n"
	local milestoneLine = select(2, string.gsub(milestoneText, "\n", "\n")) - 1
	local milestone = checkDirect("src/lib.rs", milestoneText, { [milestoneLine] = true, [milestoneLine + 1] = true })
	report(not milestone.ok and string.find(milestone.summary, "milestone 6", 1, true) ~= nil, "the comments gate fails on an added // milestone 6", milestone.summary)
	local adrText = runtime.readFile(`{wt.dir}/src/lib.luau`) .. "-- ADR-012\n"
	local adrLine = select(2, string.gsub(adrText, "\n", "\n"))
	local adr = checkDirect("src/lib.luau", adrText, { [adrLine] = true })
	report(not adr.ok and string.find(adr.summary, "ADR-012", 1, true) ~= nil, "the comments gate fails on an added -- ADR-012", adr.summary)
	runtime.writeFile(`{wt.dir}/src/new.rs`, "fn first() {}\n" .. string.rep("// A reason that belongs in a note.\n", 7) .. "fn new() {}\n")
	local unlimited, layeredUnlimited = gate(), gate(false, true)
	report(
		unlimited.ok and layeredUnlimited.ok and string.find(layeredUnlimited.summary, "sets no limit", 1, true) ~= nil,
		"an added 7-line // block passes the comments gate with base and a target alone, on either fixture pack, since neither sets a limit",
		`{unlimited.summary} | layered: {layeredUnlimited.summary}`
	)
	local long, layeredLong = gate(true), gate(true, true)
	report(
		not long.ok
			and string.find(long.summary, "block of 7 implementation comment lines, more than 6", 1, true) ~= nil
			and not layeredLong.ok
			and string.find(layeredLong.summary, "block of 7 implementation comment lines, more than 6", 1, true) ~= nil,
		"and fails with the example person's layer, which carries the six-line limit, on either target",
		`{long.summary} | layered: {layeredLong.summary}`
	)
	local six = checkDirect("src/new.rs", "fn first() {}\n" .. string.rep("// A reason short enough.\n", 6) .. "fn new() {}\n", nil, 6)
	report(six.ok, "and passes on an added block of 6, the person's limit", six.summary)
	-- Comments by kind: a doc comment is API documentation and has no limit.
	local doc = checkDirect("src/new.rs", string.rep("/// What the function returns, and when it fails.\n", 12) .. "pub fn new() {}\n", nil, 6)
	report(doc.ok, "the comments gate passes on an added 12-line /// block, a doc comment", doc.summary)
	local luauDoc = checkDirect("src/new.luau", string.rep("--- What the function returns, and when it fails.\n", 12) .. "local function new() end\n", nil, 6)
	report(luauDoc.ok, "and on an added 12-line --- block in Luau", luauDoc.summary)
	local docPlan = checkDirect("src/new.rs", "/// Kept since milestone 6.\npub fn new() {}\n", nil, 6)
	report(not docPlan.ok and string.find(docPlan.summary, "milestone 6", 1, true) ~= nil, "the comments gate fails on an added /// milestone 6: a doc comment still names no plan", docPlan.summary)
	local mixed = checkDirect("src/new.rs", "fn first() {}\n" .. string.rep("/// What it returns.\n", 4) .. string.rep("// Why it is this way.\n", 4) .. "pub fn new() {}\n", nil, 6)
	report(mixed.ok, "4 /// lines then 4 // lines are two blocks, neither past the limit", mixed.summary)
	-- A file's opening comment is module documentation, as //! is in Rust.
	local header = string.rep("-- What this module does, and how it is used.\n", 12)
	local moduleDoc = checkDirect("src/new.luau", header .. "local module = {}\nreturn module\n", nil, 6)
	report(moduleDoc.ok, "the comments gate passes on an added 12-line opening -- block, the file's module documentation", moduleDoc.summary)
	local afterCode = checkDirect("src/new.luau", "local module = {}\n" .. header .. "return module\n", nil, 6)
	report(
		not afterCode.ok and string.find(afterCode.summary, "block of 12 implementation comment lines, more than 6", 1, true) ~= nil,
		"the same 12-line -- block after the first line of code fails, past the limit at 7",
		afterCode.summary
	)
	local modulePlan = checkDirect("src/new.luau", "-- What this module does, since milestone 6.\n" .. header .. "local module = {}\nreturn module\n", nil, 6)
	report(
		not modulePlan.ok and string.find(modulePlan.summary, "milestone 6", 1, true) ~= nil,
		"the comments gate fails on an added opening block naming milestone 6: module documentation still names no plan",
		modulePlan.summary
	)
	reset()
	runtime.writeFile(`{wt.dir}/src/with spaces.luau`, "-- ADR-099\nreturn 1\n")
	local spaced = gate()
	report(
		not spaced.ok and string.find(spaced.summary, "src/with spaces.luau:1", 1, true) ~= nil,
		"the comments plug judges an untracked file whose path holds a space",
		spaced.summary
	)
	reset()
	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, base)
end
