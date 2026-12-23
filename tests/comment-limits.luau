--!strict
-- Comment length limits for module headers, doc comments and implementation
-- comments: validation, gate enforcement on Rust and Luau fixture repositories
-- (added lines only, full length on partly added blocks, public vs private
-- declarations, `public: true`, and `--!strict` exclusion), and `limen notes
-- baseline` counts per kind. Run from tests/run or tests/only comment-limits.

local comments = require("@notes/comments")
local runtime = require("@runtime")
local schema = require("@schema")
local snapshot = require("@workflow/snapshot")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = (string.gsub(string.gsub(runtime.cwd(), "\\", "/"), "/$", ""))

local function scratch(label: string): string
	local dir = `{runtime.tempDir()}/limen-tests-{label}-{string.sub(runtime.sha256(tostring(os.clock()) .. tostring(math.random())), 1, 8)}`
	workspace.makeDirs(runtime :: any, dir)
	return dir
end

local function write(path: string, contents: unknown)
	local parent = string.match(path, "^(.*)/[^/]+$")
	if parent then
		workspace.makeDirs(runtime :: any, parent)
	end
	local text = if typeof(contents) == "string" then contents else runtime.jsonEncode(contents) .. "\n"
	runtime.writeFile(path, text)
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

local function git(dir: string, args: { string }): runtime.RunResult
	local full = { "-C", dir }
	table.move(args, 1, #args, 3, full)
	return runtime.run("git", full)
end

local function has(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function writePerson(dir: string, rules: { { [string]: any } })
	write(`{dir}/pack.json`, {
		id = "limits-person",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		policies = { comments = "policies/comments.json" },
	})
	write(`{dir}/policies/comments.json`, {
		id = "comments",
		version = "0.1.0",
		source = "fixture comment limits",
		rules = rules,
	})
end

return function(report: Report)
	local base = scratch("comment-limits")

	-- 1. Policy validation: accepts all three checks, refuses unknown checks and bad options.
	do
		local validPolicy = {
			rules = {
				{ id = "implementation-lines", check = "implementation-lines", max = 6 },
				{ id = "module-lines", check = "module-lines", max = 10 },
				{ id = "doc-lines", check = "doc-lines", max = 8 },
			},
		}
		local validProblems = comments.validate(validPolicy)
		local validPublic = comments.validate({
			rules = {
				{ id = "doc-lines", check = "doc-lines", max = 8, public = true },
			},
		})
		local parsed = comments.limits(validPolicy)
		local parsedPublic = comments.limits({
			rules = {
				{ id = "doc-lines", check = "doc-lines", max = 8, public = true },
			},
		})
		report(
			#validProblems == 0
				and #validPublic == 0
				and parsed.implementation == 6
				and parsed.module == 10
				and parsed.doc == 8
				and parsed.docPublic == false
				and parsedPublic.doc == 8
				and parsedPublic.docPublic == true,
			"comments.validate accepts implementation-lines, module-lines and doc-lines (with optional public) and comments.limits reads each",
			table.concat(validProblems, "; ")
		)

		local unknownProblems = comments.validate({
			rules = {
				{ id = "weird", check = "line-count", max = 5 },
			},
		})
		report(
			#unknownProblems == 1 and has(unknownProblems[1], "weird") and has(unknownProblems[1], "line-count"),
			"an unknown check in the comments policy fails validation, naming the rule and check",
			table.concat(unknownProblems, "; ")
		)

		local badMax = comments.validate({
			rules = {
				{ id = "module-lines", check = "module-lines", max = 0 },
				{ id = "doc-lines", check = "doc-lines", max = 2.5 },
			},
		})
		local badPublic = comments.validate({
			rules = {
				{ id = "doc-lines", check = "doc-lines", max = 5, public = "yes" },
				{ id = "module-lines", check = "module-lines", max = 5, public = true },
			},
		})
		report(
			#badMax == 2 and #badPublic == 2,
			"non-positive or fractional max, non-boolean public, and public on a non-doc rule each fail validation",
			`badMax={table.concat(badMax, "; ")} | badPublic={table.concat(badPublic, "; ")}`
		)

		-- End-to-end `limen validate` on a pack with an unknown comments check fails.
		local badPack = `{base}/bad-comments-pack`
		writePerson(badPack, { { id = "mystery", check = "not-a-check", max = 4 } })
		local valRes = runtime.run(runtime.executable, { "run", `{ROOT}/limen.luau`, "validate", badPack }, { cwd = ROOT, env = { LIMEN_PERSON = "" } })
		report(
			not valRes.ok and has(valRes.stdout .. valRes.stderr, "not-a-check"),
			"limen validate refuses a pack whose comments policy names an unknown check",
			(string.gsub(valRes.stdout .. valRes.stderr, "%s+$", ""))
		)
	end

	-- 2. Luau `--!strict` is excluded from the module header block.
	do
		local strictHeader = "--!strict\n-- Line 1.\n-- Line 2.\n-- Line 3.\n\nlocal M = {}\nreturn M\n"
		local strictLines = comments.lines("src/strict.luau", strictHeader)
		local strictSizes = comments.blocks(strictLines)
		local strictOnly = comments.lines("src/only.luau", "--!strict\n--!native\nlocal x = 1\n")
		local strictGap = comments.lines("src/gap.luau", "--!strict\n\n-- Header after gap.\n-- Second line.\n\nlocal x = 1\n")
		report(
			#strictLines == 3
				and strictLines[1].line == 2
				and strictLines[1].kind == "module"
				and strictSizes[1] == 3
				and #strictOnly == 0
				and #strictGap == 2
				and strictGap[1].kind == "module"
				and strictGap[1].line == 3,
			"Luau --!strict and --!native directives are not counted in module headers, and a header after a blank line still counts as module",
			`strict={#strictLines}, only={#strictOnly}, gap={#strictGap}`
		)
	end

	-- 3. Fixture repository with Rust and Luau files, worktree, and gate runner.
	local root, repo = `{base}/context`, `{base}/example`
	workspace.makeDirs(runtime :: any, `{root}/targets`)
	copyTree(`{ROOT}/tests/fixtures/sprint/pack`, `{root}/packs/example`)
	copyTree(`{ROOT}/packs/base`, `{root}/packs/base`)
	copyTree(`{ROOT}/schemas`, `{root}/schemas`)
	write(`{root}/targets/example.json`, {
		id = "example",
		path = "../example",
		pack = "example@0.1.0",
		worktrees = "../{id}-runs",
	})

	local personPrivate = `{base}/person-private`
	writePerson(personPrivate, {
		{ id = "implementation-lines", check = "implementation-lines", max = 3 },
		{ id = "module-lines", check = "module-lines", max = 3 },
		{ id = "doc-lines", check = "doc-lines", max = 3 },
	})
	local personPublic = `{base}/person-public`
	writePerson(personPublic, {
		{ id = "implementation-lines", check = "implementation-lines", max = 3 },
		{ id = "module-lines", check = "module-lines", max = 3 },
		{ id = "doc-lines", check = "doc-lines", max = 3, public = true },
	})

	workspace.makeDirs(runtime :: any, `{repo}/src`)
	git(repo, { "init", "-q", "-b", "main" })
	git(repo, { "config", "user.name", "Fixture" })
	git(repo, { "config", "user.email", "fixture@example.invalid" })

	-- Committed base holds existing over-limit blocks (5 lines each) and a
	-- 3-line header fixture in both Rust and Luau.
	write(
		`{repo}/src/existing.rs`,
		table.concat({
			"//! Existing module line 1.",
			"//! Existing module line 2.",
			"//! Existing module line 3.",
			"//! Existing module line 4.",
			"//! Existing module line 5.",
			"",
			"/// Existing public doc 1.",
			"/// Existing public doc 2.",
			"/// Existing public doc 3.",
			"/// Existing public doc 4.",
			"/// Existing public doc 5.",
			"pub fn public_api() {}",
			"",
			"/// Existing private doc 1.",
			"/// Existing private doc 2.",
			"/// Existing private doc 3.",
			"/// Existing private doc 4.",
			"/// Existing private doc 5.",
			"fn private_helper() {}",
			"",
			"// Existing impl 1.",
			"// Existing impl 2.",
			"// Existing impl 3.",
			"// Existing impl 4.",
			"// Existing impl 5.",
			"fn after_impl() {}",
		}, "\n") .. "\n"
	)

	write(
		`{repo}/src/extend.rs`,
		table.concat({
			"//! Short header 1.",
			"//! Short header 2.",
			"//! Short header 3.",
			"",
			"pub fn keep() {}",
		}, "\n") .. "\n"
	)

	write(
		`{repo}/src/existing.luau`,
		table.concat({
			"--!strict",
			"-- Existing module line 1.",
			"-- Existing module line 2.",
			"-- Existing module line 3.",
			"-- Existing module line 4.",
			"-- Existing module line 5.",
			"",
			"local M = {}",
			"",
			"--- Existing public doc 1.",
			"--- Existing public doc 2.",
			"--- Existing public doc 3.",
			"--- Existing public doc 4.",
			"--- Existing public doc 5.",
			"function M.public_api() end",
			"",
			"--- Existing private doc 1.",
			"--- Existing private doc 2.",
			"--- Existing private doc 3.",
			"--- Existing private doc 4.",
			"--- Existing private doc 5.",
			"local function private_helper() end",
			"",
			"-- Existing impl 1.",
			"-- Existing impl 2.",
			"-- Existing impl 3.",
			"-- Existing impl 4.",
			"-- Existing impl 5.",
			"local afterImpl = 1",
			"",
			"return table.freeze(M)",
		}, "\n") .. "\n"
	)

	write(
		`{repo}/src/extend.luau`,
		table.concat({
			"--!strict",
			"-- Short header 1.",
			"-- Short header 2.",
			"-- Short header 3.",
			"",
			"local M = {}",
			"return M",
		}, "\n") .. "\n"
	)

	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", "feat: add Rust and Luau fixtures" })

	local wt = workspace.addWorktree(runtime :: any, {
		checkout = repo,
		base = "main",
		dir = `{base}/example-runs/limits`,
		branch = "limen/comment-limits-test",
	}) :: any

	local plugRuns = 0
	local function runGate(personDir: string?): workflow.Result
		plugRuns += 1
		local before = schema.person.chosen()
		schema.person.use(personDir)
		local runDir = `{base}/runs/comment-limits`
		workspace.makeDirs(runtime :: any, runDir)
		local snapPath = snapshot.write({
			run = {
				id = "comment-limits",
				root = root,
				dir = runDir,
				pins = {},
				inputs = {},
				workflow = { id = "comment-limits", version = "0.1.0", start = "comments", nodes = {} },
			} :: any,
			node = { id = "comments", kind = "gate" } :: any,
			attempt = plugRuns,
			state = { worktree = wt, brief = { target = "example" } },
			sharedState = { worktree = wt, brief = { target = "example" } },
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
			return { ok = false, summary = first, feedback = findings }
		end
		return { ok = false, summary = "the check could not run", feedback = { res.stderr } }
	end

	local function reset()
		git(wt.dir, { "checkout", "--quiet", "--", "." })
		git(wt.dir, { "clean", "-q", "-f", "--", "src" })
	end

	-- 3a. Unchanged over-limit blocks pass when only code is added to those files.
	runtime.writeFile(`{wt.dir}/src/existing.rs`, runtime.readFile(`{wt.dir}/src/existing.rs`) .. "fn added_code() {}\n")
	runtime.writeFile(`{wt.dir}/src/existing.luau`, runtime.readFile(`{wt.dir}/src/existing.luau`) .. "-- ok\n")
	local unchangedRes = runGate(personPublic)
	report(
		unchangedRes.ok,
		"unchanged over-limit module headers, doc comments and implementation blocks pass even with public: true",
		unchangedRes.summary
	)
	reset()

	-- 3b. Added blocks within limits pass (including 3-line Luau header after --!strict).
	write(
		`{wt.dir}/src/within.rs`,
		table.concat({
			"//! Header 1.",
			"//! Header 2.",
			"//! Header 3.",
			"",
			"/// Private doc 1.",
			"/// Private doc 2.",
			"/// Private doc 3.",
			"fn ok_private() {}",
			"",
			"// Impl 1.",
			"// Impl 2.",
			"// Impl 3.",
			"fn ok_impl() {}",
		}, "\n") .. "\n"
	)
	write(
		`{wt.dir}/src/within.luau`,
		table.concat({
			"--!strict",
			"-- Header 1.",
			"-- Header 2.",
			"-- Header 3.",
			"",
			"local M = {}",
			"",
			"--- Private doc 1.",
			"--- Private doc 2.",
			"--- Private doc 3.",
			"local function okPrivate() end",
			"",
			"-- Impl 1.",
			"-- Impl 2.",
			"-- Impl 3.",
			"local x = 1",
			"return M",
		}, "\n") .. "\n"
	)
	local withinRes = runGate(personPrivate)
	report(
		withinRes.ok,
		"added module headers, private doc comments and implementation blocks at the exact limit pass in Rust and Luau",
		withinRes.summary
	)
	reset()

	-- 3c. Added module headers over the limit fail in Rust and Luau, naming file, line, sizes and note hint.
	write(`{wt.dir}/src/over_mod.rs`, string.rep("//! Too long.\n", 5) .. "\npub fn f() {}\n")
	write(`{wt.dir}/src/over_mod.luau`, "--!strict\n" .. string.rep("-- Too long.\n", 5) .. "\nlocal M = {}\nreturn M\n")
	local overMod = runGate(personPrivate)
	local overModText = table.concat(overMod.feedback or {}, "\n")
	report(
		not overMod.ok
			and has(overModText, "src/over_mod.rs:1")
			and has(overModText, "module header of 5 lines, more than 3; move the reasons to a note")
			and has(overModText, "src/over_mod.luau:2")
			and has(overModText, "src/over_mod.luau:2 is in a module header of 5 lines, more than 3; move the reasons to a note"),
		"added module headers over the limit fail in Rust and Luau, naming file, line, block size, limit and moving reasons to a note",
		overModText
	)
	reset()

	-- 3d. Extending an existing header by one added line judges it by its full length.
	write(
		`{wt.dir}/src/extend.rs`,
		table.concat({
			"//! Short header 1.",
			"//! Short header 2.",
			"//! Short header 3.",
			"//! Added line 4.",
			"",
			"pub fn keep() {}",
		}, "\n") .. "\n"
	)
	write(
		`{wt.dir}/src/extend.luau`,
		table.concat({
			"--!strict",
			"-- Short header 1.",
			"-- Short header 2.",
			"-- Short header 3.",
			"-- Added line 4.",
			"",
			"local M = {}",
			"return M",
		}, "\n") .. "\n"
	)
	local extRes = runGate(personPrivate)
	local extText = table.concat(extRes.feedback or {}, "\n")
	report(
		not extRes.ok
			and has(extText, "src/extend.rs:4 is in a module header of 4 lines, more than 3; move the reasons to a note")
			and has(extText, "src/extend.luau:5 is in a module header of 4 lines, more than 3; move the reasons to a note"),
		"partly added module headers are judged by their full block length in Rust and Luau",
		extText
	)
	reset()

	-- 3e. Added doc comments over the limit on private declarations fail in Rust and Luau.
	write(
		`{wt.dir}/src/private_docs.rs`,
		table.concat({
			"//! Short.",
			"",
			"/// Private fn 1.",
			"/// Private fn 2.",
			"/// Private fn 3.",
			"/// Private fn 4.",
			"fn secret() {}",
			"",
			"/// Crate-only fn 1.",
			"/// Crate-only fn 2.",
			"/// Crate-only fn 3.",
			"/// Crate-only fn 4.",
			"pub(crate) fn internal() {}",
		}, "\n") .. "\n"
	)
	write(
		`{wt.dir}/src/private_docs.luau`,
		table.concat({
			"--!strict",
			"-- Short.",
			"",
			"local M = {}",
			"local Helper = {}",
			"",
			"--- Private fn 1.",
			"--- Private fn 2.",
			"--- Private fn 3.",
			"--- Private fn 4.",
			"local function secret() end",
			"",
			"--- Private type 1.",
			"--- Private type 2.",
			"--- Private type 3.",
			"--- Private type 4.",
			"type Internal = number",
			"",
			"--- Other table 1.",
			"--- Other table 2.",
			"--- Other table 3.",
			"--- Other table 4.",
			"function Helper.run() end",
			"",
			"return M",
		}, "\n") .. "\n"
	)
	local privRes = runGate(personPrivate)
	local privText = table.concat(privRes.feedback or {}, "\n")
	report(
		not privRes.ok
			and has(privText, "src/private_docs.rs:3 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(privText, "src/private_docs.rs:9 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(privText, "src/private_docs.luau:7 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(privText, "src/private_docs.luau:13 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(privText, "src/private_docs.luau:19 is in a block of 4 doc comment lines, more than 3; move the reasons to a note"),
		"added doc comments over the limit on private declarations fail in Rust and Luau, naming file, line, size and limit",
		privText
	)
	reset()

	-- 3f. Added doc comments over the limit on public declarations pass by default,
	--     and fail when the rule sets `public: true`.
	write(
		`{wt.dir}/src/public_docs.rs`,
		table.concat({
			"/// Top-of-file public fn 1.",
			"/// Top-of-file public fn 2.",
			"/// Top-of-file public fn 3.",
			"/// Top-of-file public fn 4.",
			"#[inline]",
			"pub fn top_api() {}",
			"",
			"/**",
			" * Public struct 1.",
			" * Public struct 2.",
			" * Public struct 3.",
			" */",
			"pub struct PublicThing;",
		}, "\n") .. "\n"
	)
	write(
		`{wt.dir}/src/public_docs.luau`,
		table.concat({
			"--!strict",
			"-- Short.",
			"",
			"--- Exported type 1.",
			"--- Exported type 2.",
			"--- Exported type 3.",
			"--- Exported type 4.",
			"export type PublicType = string",
			"",
			"local api = {}",
			"",
			"--- Public fn dot 1.",
			"--- Public fn dot 2.",
			"--- Public fn dot 3.",
			"--- Public fn dot 4.",
			"function api.greet() end",
			"",
			"--- Public fn assign 1.",
			"--- Public fn assign 2.",
			"--- Public fn assign 3.",
			"--- Public fn assign 4.",
			"api.wave = function() end",
			"",
			"--- Public method 1.",
			"--- Public method 2.",
			"--- Public method 3.",
			"--- Public method 4.",
			"function api:call() end",
			"",
			"return table.freeze(api)",
		}, "\n") .. "\n"
	)
	local pubDefault = runGate(personPrivate)
	report(
		pubDefault.ok,
		"added doc comments over the limit on public declarations pass in Rust and Luau unless public: true",
		pubDefault.summary .. " | " .. table.concat(pubDefault.feedback or {}, "; ")
	)
	local pubStrict = runGate(personPublic)
	local pubStrictText = table.concat(pubStrict.feedback or {}, "\n")
	report(
		not pubStrict.ok
			and has(pubStrictText, "src/public_docs.rs:1 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(pubStrictText, "src/public_docs.rs:8 is in a block of 5 doc comment lines, more than 3; move the reasons to a note")
			and has(pubStrictText, "src/public_docs.luau:4 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(pubStrictText, "src/public_docs.luau:12 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(pubStrictText, "src/public_docs.luau:18 is in a block of 4 doc comment lines, more than 3; move the reasons to a note")
			and has(pubStrictText, "src/public_docs.luau:24 is in a block of 4 doc comment lines, more than 3; move the reasons to a note"),
		"the same public doc comments fail when doc-lines sets public: true",
		pubStrictText
	)
	reset()

	-- 4. `limen notes baseline` counts over-limit blocks per kind for each configured limit.
	do
		-- Fixture repo holds 4 module headers (2 over 3), 4 doc blocks (2 private
		-- and 2 public, all 5 lines), and 2 implementation blocks (both 5 lines).
		local basePriv = runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "notes", "baseline", `{root}/targets/example.json` },
			{ cwd = ROOT, env = { LIMEN_PERSON = personPrivate } }
		)
		local basePub = runtime.run(
			runtime.executable,
			{ "run", `{ROOT}/limen.luau`, "notes", "baseline", `{root}/targets/example.json` },
			{ cwd = ROOT, env = { LIMEN_PERSON = personPublic } }
		)
		local privDocLine = string.match(basePriv.stdout, "doc comments: [^\r\n]*") or ""
		local privModLine = string.match(basePriv.stdout, "module documentation: [^\r\n]*") or ""
		local privImplLine = string.match(basePriv.stdout, "implementation comments: [^\r\n]*") or ""
		local pubDocLine = string.match(basePub.stdout, "doc comments: [^\r\n]*") or ""
		report(
			basePriv.ok
				and has(privDocLine, "doc comments: 4 block(s); longer than the limit of 3 line(s): 2;")
				and has(privModLine, "module documentation: 4 block(s); longer than the limit of 3 line(s): 2;")
				and has(privImplLine, "implementation comments: 2 block(s); longer than the limit of 3 line(s): 2;"),
			"limen notes baseline reports over-limit block counts per kind, excluding public doc comments by default",
			(string.gsub(basePriv.stdout .. basePriv.stderr, "%s+$", ""))
		)
		report(
			basePub.ok and has(pubDocLine, "doc comments: 4 block(s); longer than the limit of 3 line(s): 4;"),
			"limen notes baseline includes public doc comments when doc-lines sets public: true",
			pubDocLine
		)
	end

	workspace.removeWorktree(runtime :: any, wt, true)
	workspace.remove(runtime, base)
end
