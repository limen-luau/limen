--!strict
-- Seated pack guides and switching parts off:
--
--   * a seated pack's guides appear in every agent packet (implement, condense,
--     document) after the role's own guides, headed by pack and id, ordered by
--     seat key then manifest order, with full provenance and seatedGuidesBytes;
--   * a higher layer declaring the same guide id replaces the lower guide in
--     place and shows the higher text; personal layers never enter seated packs;
--   * an id in `off` removes a guide, a check, or both (including inherited and
--     replaced entries), and the commands gate summary counts checks left off;
--   * an unknown id in `off`, a missing guide file, a non-Markdown guide path,
--     and a duplicate guide id each fail validation naming the seat or pack;
--   * packet version is bumped while older version 10 packets render unchanged.
--
-- Run from tests/run or tests/only seated-guides.

local agent = require("@work/agent")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT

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

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function shaOf(path: string): string
	return runtime.sha256(runtime.readFile(path))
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

local function commandsCheckOf(view: workflow.View): workflow.CheckRecord?
	local implRec = visit(view, "implement")
	for _, check in (implRec and implRec.checks) or {} do
		if check.node == "commands" then
			return check
		end
	end
	return nil
end

local function cleanupView(view: workflow.View)
	local tree = view.checkpoint.state.worktree
	if tree then
		pcall(workspace.removeWorktree, runtime :: any, tree, true)
	end
	local temp = `{runtime.tempDir()}/limen/{view.run.id}`
	if runtime.isDir(temp) then
		pcall(workspace.remove, runtime, temp)
	end
end

-- Writes a simple seated check script that logs its run into settings.recordFile
-- and exits 0 (or 1 when settings.failIds lists its id).
local CHECK_SCRIPT = table.concat({
	'local runtime = require("@runtime")',
	"local id = runtime.args[1]",
	"local settingsPath = runtime.args[2]",
	"local settings = runtime.jsonDecode(runtime.readFile(settingsPath))",
	"if type(settings.recordFile) == 'string' and settings.recordFile ~= '' then",
	"	local prev = if runtime.isFile(settings.recordFile) then runtime.readFile(settings.recordFile) else ''",
	"	runtime.writeFile(settings.recordFile, prev .. id .. '\\n')",
	"end",
	"if type(settings.failIds) == 'table' then",
	"	for _, bad in settings.failIds do",
	"		if bad == id then",
	"			runtime.print(id .. ' failed')",
	"			runtime.exit(1)",
	"		end",
	"	end",
	"end",
	"runtime.print(id .. ' passed')",
	"runtime.exit(0)",
}, "\n") .. "\n"

local function ensureLuaurc(rootDir: string)
	if not runtime.isFile(`{rootDir}/.luaurc`) then
		write(`{rootDir}/.luaurc`, { aliases = { runtime = `{ROOT}/src/runtime` } })
	end
end

-- Installs neutral fixture packs `alpha`, `style-base`, and `style` (extending
-- `style-base`, replacing `tone` guide in place, sharing `tone` across guides
-- and checks, plus guide-only `clarity` and check-only `layout`).
local function installStyleFixtures(rootDir: string)
	ensureLuaurc(rootDir)

	local alphaDir = `{rootDir}/packs/alpha`
	write(`{alphaDir}/pack.json`, {
		id = "alpha",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		guides = {
			{ id = "first", path = "guides/first.md", claim = "Keep opening lines direct." },
			{ id = "second", path = "guides/second.markdown", claim = "Keep headings short." },
		},
	})
	write(`{alphaDir}/guides/first.md`, "# Alpha First\n\nState the outcome in line one.\n")
	write(`{alphaDir}/guides/second.markdown`, "# Alpha Second\n\nKeep headings short and plain.\n")

	local baseDir = `{rootDir}/packs/style-base`
	write(`{baseDir}/pack.json`, {
		id = "style-base",
		version = "0.1.0",
		extends = runtime.jsonArray({}),
		roles = runtime.jsonArray({}),
		guides = {
			{ id = "tone", path = "guides/base-tone.md", claim = "Use the base tone." },
			{ id = "clarity", path = "guides/clarity.md", claim = "Keep sentences concise." },
		},
		checks = {
			{
				id = "tone",
				claim = "The base tone check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "tone", "{settings}" },
			},
			{
				id = "layout",
				claim = "The layout check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "layout", "{settings}" },
			},
		},
	})
	write(`{baseDir}/guides/base-tone.md`, "# Base Tone\n\nLOWER-LAYER-TONE-TEXT should be replaced.\n")
	write(`{baseDir}/guides/clarity.md`, "# Clarity\n\nINHERITED-CLARITY-TEXT: keep each sentence short.\n")
	write(`{baseDir}/check.luau`, CHECK_SCRIPT)

	local styleDir = `{rootDir}/packs/style`
	write(`{styleDir}/pack.json`, {
		id = "style",
		version = "0.1.0",
		extends = { "style-base@0.1.0" },
		roles = runtime.jsonArray({}),
		guides = {
			{ id = "tone", path = "guides/tone.md", claim = "Write in a direct, plain tone." },
		},
		checks = {
			{
				id = "tone",
				claim = "The style tone check passes",
				run = { runtime.executable, "run", "{pack}/check.luau", "tone", "{settings}" },
			},
		},
	})
	write(`{styleDir}/guides/tone.md`, "# Style Tone\n\nHIGHER-LAYER-TONE-TEXT: write directly without filler.\n")
	write(`{styleDir}/check.luau`, CHECK_SCRIPT)
end

local function fullSprintWorkflow(base: string): string
	local file = `{base}/seated-guides-sprint.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "document-plan" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			document = { retries = 0, checks = { "document-paths" } },
		},
	})
	return file
end

local function commandsOnlyWorkflow(base: string): string
	local file = `{base}/seated-guides-commands.json`
	write(file, {
		extends = fixtures.SPRINT,
		remove = { "setup", "preflight", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
		patch = {
			worktree = { next = "implement" },
			implement = { retries = 0, checks = { "commands", "ownership", "paths" } },
			commit = { next = "review" },
		},
	})
	return file
end

local function readLines(path: string): { string }
	if not runtime.isFile(path) then
		return {}
	end
	local out: { string } = {}
	for line in string.gmatch(runtime.readFile(path), "[^\r\n]+") do
		table.insert(out, line)
	end
	return out
end

return function(report: Report)
	local impl = shared.registry()

	-- 1. Seated pack guides reach every agent node (implement, condense, document)
	--    after role guides, ordered by seat key then manifest order, with higher-
	--    layer replacement, provenance, total byte size, and no personal layer leak.
	do
		local sf = fixtures.new(nil)
		installStyleFixtures(sf.root)

		-- Give both engineer and technical-writer a role guide in reads.pack.
		write(`{sf.root}/packs/example/guides/role-eng.md`, "# Role Engineer\n\nROLE-ENGINEER-GUIDE.\n")
		write(`{sf.root}/packs/example/guides/role-doc.md`, "# Role Writer\n\nROLE-WRITER-GUIDE.\n")
		local engRolePath = `{sf.root}/packs/example/roles/engineer.json`
		local engRole = runtime.jsonDecode(runtime.readFile(engRolePath)) :: any
		engRole.reads.pack = { "roles/engineer.json", "guides/role-eng.md" }
		write(engRolePath, engRole)
		local docRolePath = `{sf.root}/packs/example/roles/technical-writer.json`
		local docRole = runtime.jsonDecode(runtime.readFile(docRolePath)) :: any
		docRole.reads.pack = { "roles/technical-writer.json", "guides/role-doc.md" }
		write(docRolePath, docRole)

		-- Personal layer declaring a guide and overriding `tone` must NOT enter seated packs.
		local personDir = `{sf.base}/person-layer`
		write(`{personDir}/pack.json`, {
			id = "personal",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "tone", path = "guides/person-tone.md", claim = "Personal tone." },
				{ id = "personal-only", path = "guides/personal.md", claim = "Personal rule." },
			},
		})
		write(`{personDir}/guides/person-tone.md`, "# Person Tone\n\nPERSONAL-TONE-LEAK.\n")
		write(`{personDir}/guides/personal.md`, "# Personal\n\nPERSONAL-ONLY-LEAK.\n")

		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/style"] = { version = "0.1.0", settings = {} },
			["limen/alpha"] = { version = "0.1.0", settings = {} },
		}
		write(targetPath, targetData)

		local expectedBytes = #runtime.readFile(`{sf.root}/packs/alpha/guides/first.md`)
			+ #runtime.readFile(`{sf.root}/packs/alpha/guides/second.markdown`)
			+ #runtime.readFile(`{sf.root}/packs/style/guides/tone.md`)
			+ #runtime.readFile(`{sf.root}/packs/style-base/guides/clarity.md`)

		local prevPerson = schema.person.chosen()
		local okRun, errRun = pcall(function()
			schema.person.use(personDir)
			local wfFile = fullSprintWorkflow(sf.base)
			local started = shared.start(sf, "interactive", wfFile, impl)
			local dir = started.dir

			-- Drive implement -> condense -> document.
			shared.driveNode(dir, "good", impl)
			shared.driveNode(dir, "good", impl)

			local implMd = runtime.readFile(`{dir}/packets/implement-1.md`)
			local implData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/implement-1.json`)) :: any
			local condenseMd = runtime.readFile(`{dir}/packets/condense-1.md`)
			local condenseData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/condense-1.json`)) :: any
			local docMd = runtime.readFile(`{dir}/packets/document-1.md`)
			local docData = runtime.jsonDecode(runtime.readFile(`{dir}/packets/document-1.json`)) :: any

			-- Ordering in implement: role guide -> pack guides (base/reuse, personal/*) -> seated guides (alpha/first -> alpha/second -> style/tone -> style-base/clarity).
			local pRole = string.find(implMd, "\n### guides/role-eng.md\n", 1, true)
			local pReuse = string.find(implMd, "\n### base/reuse\n", 1, true)
			local pFirst = string.find(implMd, "\n### alpha/first\n", 1, true)
			local pSecond = string.find(implMd, "\n### alpha/second\n", 1, true)
			local pTone = string.find(implMd, "\n### style/tone\n", 1, true)
			local pClarity = string.find(implMd, "\n### style-base/clarity\n", 1, true)
			local orderOk = pRole ~= nil
				and pReuse ~= nil
				and pFirst ~= nil
				and pSecond ~= nil
				and pTone ~= nil
				and pClarity ~= nil
				and pRole < pReuse
				and pReuse < pFirst
				and pFirst < pSecond
				and pSecond < pTone
				and pTone < pClarity

			local higherNotLower = contains(implMd, "HIGHER-LAYER-TONE-TEXT")
				and not contains(implMd, "LOWER-LAYER-TONE-TEXT")
				and contains(implMd, "INHERITED-CLARITY-TEXT")
			local noPersonLeak = typeof(implData.seatedGuides) == "table" and #implData.seatedGuides == 4
			if noPersonLeak then
				for _, entry in implData.seatedGuides do
					if
						entry.pack == "personal"
						or contains(entry.text or "", "PERSONAL-TONE-LEAK")
						or contains(entry.text or "", "PERSONAL-ONLY-LEAK")
					then
						noPersonLeak = false
						break
					end
				end
			end

			report(
				orderOk
					and higherNotLower
					and noPersonLeak
					and implData.packet == agent.PACKET
					and agent.PACKET == 11
					and agent.render(implData) == implMd,
				"seated guides appear in implement after role and pack guides, headed by pack and id, in seat-key then manifest order, with higher-layer replacement and no personal layer in seated packs",
				`orderOk={tostring(orderOk)}; packet={tostring(implData.packet)}; seatedGuidesBytes={tostring(implData.sources and implData.sources.seatedGuidesBytes)}`
			)

			-- Provenance on implement packet: role guide + 3 pack guides (base/reuse, personal/tone, personal/personal-only) + 4 seated guides, exact hashes, and seatedGuidesBytes.
			local src = implData.sources
			local srcGuides = if src and typeof(src.guides) == "table" then src.guides else {}
			local withoutSources = table.clone(implData)
			withoutSources.sources = nil
			local provOk = src ~= nil
				and src.seatedGuidesBytes == expectedBytes
				and #srcGuides == 8
				and srcGuides[1].pack == "example"
				and srcGuides[1].file == "guides/role-eng.md"
				and srcGuides[1].seat == nil
				and srcGuides[2].pack == "base"
				and srcGuides[2].id == "reuse"
				and srcGuides[2].seat == nil
				and srcGuides[3].pack == "personal"
				and srcGuides[3].id == "tone"
				and srcGuides[3].seat == nil
				and srcGuides[4].pack == "personal"
				and srcGuides[4].id == "personal-only"
				and srcGuides[4].seat == nil
				and srcGuides[5].seat == "limen/alpha"
				and srcGuides[5].id == "first"
				and srcGuides[5].pack == "alpha"
				and srcGuides[5].file == "guides/first.md"
				and srcGuides[5].sha256 == shaOf(`{sf.root}/packs/alpha/guides/first.md`)
				and srcGuides[6].seat == "limen/alpha"
				and srcGuides[6].id == "second"
				and srcGuides[7].seat == "limen/style"
				and srcGuides[7].id == "tone"
				and srcGuides[7].pack == "style"
				and srcGuides[7].file == "guides/tone.md"
				and srcGuides[7].sha256 == shaOf(`{sf.root}/packs/style/guides/tone.md`)
				and srcGuides[8].seat == "limen/style"
				and srcGuides[8].id == "clarity"
				and srcGuides[8].pack == "style-base"
				and srcGuides[8].file == "guides/clarity.md"
				and srcGuides[8].sha256 == shaOf(`{sf.root}/packs/style-base/guides/clarity.md`)
				and agent.render(withoutSources) == implMd
			report(
				provOk,
				"packet provenance records every seated guide with seat, id, pack, relative file, sha256, and total seatedGuidesBytes without altering rendered Markdown",
				`expectedBytes={expectedBytes}; recordedBytes={tostring(src and src.seatedGuidesBytes)}; guides={#srcGuides}`
			)

			-- Handoff (condense) and siloed session (document) also receive all seated guides and provenance.
			local docRolePos = string.find(docMd, "\n### guides/role-doc.md\n", 1, true)
			local docFirstPos = string.find(docMd, "\n### alpha/first\n", 1, true)
			local docTonePos = string.find(docMd, "\n### style/tone\n", 1, true)
			local allNodesOk = contains(condenseMd, "\n### alpha/first\n")
				and contains(condenseMd, "\n### style/tone\n")
				and contains(condenseMd, "HIGHER-LAYER-TONE-TEXT")
				and condenseData.sources ~= nil
				and condenseData.sources.seatedGuidesBytes == expectedBytes
				and #condenseData.sources.guides == 7
				and docRolePos ~= nil
				and docFirstPos ~= nil
				and docTonePos ~= nil
				and docRolePos < docFirstPos
				and docFirstPos < docTonePos
				and docData.sources ~= nil
				and docData.sources.seatedGuidesBytes == expectedBytes
				and #docData.sources.guides == 8
			report(
				allNodesOk,
				"condense (handoff) and document (siloed session) packets also receive seated guides with provenance and total size",
				`condenseBytes={tostring(condenseData.sources and condenseData.sources.seatedGuidesBytes)}; documentBytes={tostring(docData.sources and docData.sources.seatedGuidesBytes)}`
			)

			cleanupView(workflow.read(dir))
		end)
		schema.person.use(prevPerson)
		workspace.remove(runtime, sf.base)
		if not okRun then
			report(false, "seated guides sprint run completed without error", tostring(errRun))
		end
	end

	-- 2. Switching parts off (`off`): guide-only, check-only, shared id (both),
	--    and switching off every check of a seat; gate summary counts checks off.
	do
		-- 2a. `off: ["clarity"]` (guide-only from lower layer): removes clarity guide, both checks still run.
		local sf = fixtures.new(nil)
		installStyleFixtures(sf.root)
		local logFile = `{sf.base}/checks-guide-only.txt`
		local targetPath = `{sf.root}/targets/example.json`
		local targetData = runtime.jsonDecode(runtime.readFile(targetPath)) :: { [string]: any }
		targetData.seats = {
			["limen/style"] = {
				version = "0.1.0",
				settings = { recordFile = logFile },
				off = { "clarity" },
			},
		}
		write(targetPath, targetData)

		local wfFile = commandsOnlyWorkflow(sf.base)
		local started = shared.start(sf, "interactive", wfFile, impl)
		local implMd = runtime.readFile(`{started.dir}/packets/implement-1.md`)
		local driven = shared.drive(started.dir, "good", impl)
		local cmdCheck = commandsCheckOf(driven)
		local ranIds = readLines(logFile)
		report(
			contains(implMd, "\n### style/tone\n")
				and not contains(implMd, "\n### style-base/clarity\n")
				and not contains(implMd, "INHERITED-CLARITY-TEXT")
				and cmdCheck ~= nil
				and cmdCheck.ok
				and table.concat(ranIds, ",") == "tone,layout"
				and contains(cmdCheck.summary, "2 seated check(s) passed")
				and not contains(cmdCheck.summary, "left off"),
			"off naming a guide-only id removes that guide (even from a lower layer) while all checks run",
			`ran={table.concat(ranIds, ",")}; summary={if cmdCheck then cmdCheck.summary else "none"}`
		)
		cleanupView(driven)
		workspace.remove(runtime, sf.base)

		-- 2b. `off: ["layout"]` (check-only): skips layout check, embeds all guides, summary counts 1 left off.
		local sf2 = fixtures.new(nil)
		installStyleFixtures(sf2.root)
		local logFile2 = `{sf2.base}/checks-check-only.txt`
		local targetPath2 = `{sf2.root}/targets/example.json`
		local targetData2 = runtime.jsonDecode(runtime.readFile(targetPath2)) :: { [string]: any }
		targetData2.seats = {
			["limen/style"] = {
				version = "0.1.0",
				settings = { recordFile = logFile2, failIds = { "layout" } },
				off = { "layout" },
			},
		}
		write(targetPath2, targetData2)

		local wfFile2 = commandsOnlyWorkflow(sf2.base)
		local started2 = shared.start(sf2, "interactive", wfFile2, impl)
		local implMd2 = runtime.readFile(`{started2.dir}/packets/implement-1.md`)
		local driven2 = shared.drive(started2.dir, "good", impl)
		local cmdCheck2 = commandsCheckOf(driven2)
		local ranIds2 = readLines(logFile2)
		report(
			contains(implMd2, "\n### style/tone\n")
				and contains(implMd2, "\n### style-base/clarity\n")
				and cmdCheck2 ~= nil
				and cmdCheck2.ok
				and table.concat(ranIds2, ",") == "tone"
				and contains(cmdCheck2.summary, "1 seated check(s) passed, 1 left off (limen/style: 1)"),
			"off naming a check-only id skips that check, keeps all guides, and reports 1 left off in the gate summary",
			`ran={table.concat(ranIds2, ",")}; summary={if cmdCheck2 then cmdCheck2.summary else "none"}`
		)
		cleanupView(driven2)
		workspace.remove(runtime, sf2.base)

		-- 2c. `off: ["tone"]` (both guide and check, overridden by higher layer): removes BOTH guide (higher and lower) and check.
		local sf3 = fixtures.new(nil)
		installStyleFixtures(sf3.root)
		local logFile3 = `{sf3.base}/checks-both.txt`
		local targetPath3 = `{sf3.root}/targets/example.json`
		local targetData3 = runtime.jsonDecode(runtime.readFile(targetPath3)) :: { [string]: any }
		targetData3.seats = {
			["limen/style"] = {
				version = "0.1.0",
				settings = { recordFile = logFile3, failIds = { "tone" } },
				off = { "tone" },
			},
		}
		write(targetPath3, targetData3)

		local wfFile3 = commandsOnlyWorkflow(sf3.base)
		local started3 = shared.start(sf3, "interactive", wfFile3, impl)
		local implMd3 = runtime.readFile(`{started3.dir}/packets/implement-1.md`)
		local implData3 = runtime.jsonDecode(runtime.readFile(`{started3.dir}/packets/implement-1.json`)) :: any
		local driven3 = shared.drive(started3.dir, "good", impl)
		local cmdCheck3 = commandsCheckOf(driven3)
		local ranIds3 = readLines(logFile3)
		local clarityBytes = #runtime.readFile(`{sf3.root}/packs/style-base/guides/clarity.md`)
		report(
			not contains(implMd3, "\n### style/tone\n")
				and not contains(implMd3, "HIGHER-LAYER-TONE-TEXT")
				and not contains(implMd3, "LOWER-LAYER-TONE-TEXT")
				and contains(implMd3, "\n### style-base/clarity\n")
				and implData3.sources ~= nil
				and implData3.sources.seatedGuidesBytes == clarityBytes
				and cmdCheck3 ~= nil
				and cmdCheck3.ok
				and table.concat(ranIds3, ",") == "layout"
				and contains(cmdCheck3.summary, "1 seated check(s) passed, 1 left off (limen/style: 1)"),
			"off naming a shared guide+check id removes both the winning higher-layer guide and the check and counts 1 left off",
			`ran={table.concat(ranIds3, ",")}; bytes={tostring(implData3.sources and implData3.sources.seatedGuidesBytes)}; summary={if cmdCheck3 then cmdCheck3.summary else "none"}`
		)
		cleanupView(driven3)
		workspace.remove(runtime, sf3.base)

		-- 2d. Switching off EVERY check of a seat still reports the checks left off in the gate summary.
		local sf4 = fixtures.new(nil)
		installStyleFixtures(sf4.root)
		local logFile4 = `{sf4.base}/checks-all-off.txt`
		local targetPath4 = `{sf4.root}/targets/example.json`
		local targetData4 = runtime.jsonDecode(runtime.readFile(targetPath4)) :: { [string]: any }
		targetData4.seats = {
			["limen/style"] = {
				version = "0.1.0",
				settings = { recordFile = logFile4, failIds = { "tone", "layout" } },
				off = { "tone", "layout" },
			},
		}
		write(targetPath4, targetData4)

		local wfFile4 = commandsOnlyWorkflow(sf4.base)
		local started4 = shared.start(sf4, "interactive", wfFile4, impl)
		local driven4 = shared.drive(started4.dir, "good", impl)
		local cmdCheck4 = commandsCheckOf(driven4)
		local ranIds4 = readLines(logFile4)
		report(
			cmdCheck4 ~= nil
				and cmdCheck4.ok
				and #ranIds4 == 0
				and contains(cmdCheck4.summary, "0 seated check(s) ran, 2 left off (limen/style: 2)"),
			"switching off every check of a seat runs none and still reports the count left off in the gate summary",
			if cmdCheck4 then cmdCheck4.summary else "none"
		)
		cleanupView(driven4)
		workspace.remove(runtime, sf4.base)
	end

	-- 3. Validation failures: unknown id in off, missing guide file, non-Markdown
	--    guide path, and duplicate guide id each fail naming the seat or pack.
	do
		local base = scratch("seated-guides-invalid")
		installStyleFixtures(base)

		-- 3a. Unknown id in `off`.
		local unknownOffTarget: schema.Target = {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/style"] = {
					version = "0.1.0",
					settings = {},
					off = { "no-such-part" },
				},
			},
		}
		local seatsUnknown, unknownIssues = schema.load.seats(unknownOffTarget, { root = base })
		local unknownJoined = table.concat(unknownIssues, "; ")
		report(
			seatsUnknown == nil
				and contains(unknownJoined, "limen/style")
				and contains(unknownJoined, "no-such-part"),
			"an unknown id in off fails validation naming the seat and the unknown id",
			unknownJoined
		)

		-- 3b. Missing guide file.
		local missingDir = `{base}/packs/missing-guide`
		write(`{missingDir}/pack.json`, {
			id = "missing-guide",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "tone", path = "guides/absent.md", claim = "Follow the tone guide." },
			},
		})
		local directMissing, directMissingIssues = schema.load.pack(missingDir, { person = false })
		local directMissingJoined = table.concat(directMissingIssues, "; ")
		local missingTarget: schema.Target = {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/missing-guide"] = { version = "0.1.0", settings = {} },
			},
		}
		local seatsMissing, seatsMissingIssues = schema.load.seats(missingTarget, { root = base })
		local seatsMissingJoined = table.concat(seatsMissingIssues, "; ")
		report(
			directMissing == nil
				and contains(directMissingJoined, "missing-guide")
				and contains(directMissingJoined, "guides/absent.md")
				and seatsMissing == nil
				and contains(seatsMissingJoined, "limen/missing-guide")
				and contains(seatsMissingJoined, "guides/absent.md"),
			"a missing guide file fails pack and seat loading, naming the pack or seat and the missing path",
			seatsMissingJoined
		)

		-- 3c. Non-Markdown guide path.
		local notMdDir = `{base}/packs/not-markdown`
		write(`{notMdDir}/pack.json`, {
			id = "not-markdown",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "tone", path = "guides/tone.txt", claim = "Follow the tone guide." },
			},
		})
		write(`{notMdDir}/guides/tone.txt`, "Plain text.\n")
		local notMdTarget: schema.Target = {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/not-markdown"] = { version = "0.1.0", settings = {} },
			},
		}
		local seatsNotMd, seatsNotMdIssues = schema.load.seats(notMdTarget, { root = base })
		local seatsNotMdJoined = table.concat(seatsNotMdIssues, "; ")
		report(
			seatsNotMd == nil
				and contains(seatsNotMdJoined, "limen/not-markdown")
				and contains(seatsNotMdJoined, "guides/tone.txt"),
			"a non-Markdown guide path fails loading naming the seat and path",
			seatsNotMdJoined
		)

		-- 3d. Duplicate guide id in one manifest.
		local dupDir = `{base}/packs/dup-guide`
		write(`{dupDir}/pack.json`, {
			id = "dup-guide",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "tone", path = "guides/a.md", claim = "First tone." },
				{ id = "tone", path = "guides/b.md", claim = "Second tone." },
			},
		})
		write(`{dupDir}/guides/a.md`, "# A\n")
		write(`{dupDir}/guides/b.md`, "# B\n")
		local directDup, directDupIssues = schema.load.pack(dupDir, { person = false })
		local directDupJoined = table.concat(directDupIssues, "; ")
		local dupTarget: schema.Target = {
			id = "example",
			path = ".",
			pack = "base@0.2.0",
			seats = {
				["limen/dup-guide"] = { version = "0.1.0", settings = {} },
			},
		}
		local seatsDup, seatsDupIssues = schema.load.seats(dupTarget, { root = base })
		local seatsDupJoined = table.concat(seatsDupIssues, "; ")
		report(
			directDup == nil
				and contains(directDupJoined, "dup-guide")
				and contains(directDupJoined, "tone")
				and seatsDup == nil
				and contains(seatsDupJoined, "limen/dup-guide")
				and contains(seatsDupJoined, "tone"),
			"a duplicate guide id fails validation naming the pack or seat and the duplicate id",
			seatsDupJoined
		)

		-- 3e. Older version 10 packet without seatedGuides still renders cleanly.
		local v10Packet = {
			packet = 10,
			run = "run-v10",
			node = "implement",
			attempt = 1,
			role = "engineer",
			workspace = "/tmp/ws",
			branch = "limen/run-v10",
			guides = { { path = "guides/role.md", text = "# Role\n\nKeep it plain.\n" } },
			commands = { "lune run build.luau" },
			show = "lune run limen.luau work show /runs/run-v10",
			done = "lune run limen.luau work done /runs/run-v10",
		}
		local v10Rendered = agent.render(v10Packet)
		report(
			contains(v10Rendered, "\n## Guides\n\n### guides/role.md\n\n# Role\n\nKeep it plain.\n"),
			"version 10 packets without seatedGuides render unchanged",
			`bytes={#v10Rendered}`
		)

		workspace.remove(runtime, base)
	end
end
