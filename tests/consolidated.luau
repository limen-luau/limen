--!strict
-- Consolidated mechanisms and base reuse guide:
--
--   * runBelongsToTarget, briefIdOf, and readRunView each live in exactly one
--     module under src/ (src/runs/init.luau);
--   * plug placeholder expansion lives in one function used by check, status,
--     import, launcher, and workflow sockets;
--   * unknown placeholders in check, status, import, launcher, and workflow
--     commands fail load/validation naming the socket and its allowed set;
--   * pack and `@limen` helper API staging lives in src/schema/plugs.luau and is
--     shared by src/docs/plug.luau and src/gates/init.luau;
--   * packOptionsFor and targetForDir each live in src/schema/load.luau and are
--     used by every former caller;
--   * pathKey, shortRef, and git live in src/workspace/init.luau and are used
--     by runs, coordinate, docs, and catalog;
--   * a target whose local pack extends a pack declaring a guide and replaces
--     that pack's role embeds the guide in the replacing role's packet once,
--     in layer order before seated guides, without duplicating a re-seated pack;
--   * base's reuse guide appears verbatim in an engineer packet.
--
-- Run from tests/run or tests/only consolidated.

local agent = require("@work/agent")
local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local shared = require("./fixtures/sprint/shared")
local workflow = require("@workflow")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

local EXPECTED_REUSE = "Before writing a helper, look for one: the project's shared modules, and the `@limen/*` helpers in pack scripts. When two copies must change together, extract them into one; when they only look alike, wait for a third before abstracting, since the wrong abstraction costs more than the duplication. Never reimplement parsing, matching, or reading of something the project or limen already owns; call it. If your change duplicates code, say where and why in your handoff."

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

local function countOccurrences(text: string, needle: string): number
	local count = 0
	local pos = 1
	while true do
		local found = string.find(text, needle, pos, true)
		if not found then
			break
		end
		count += 1
		pos = found + #needle
	end
	return count
end

local function collectLuauFiles(dir: string, prefix: string, out: { string })
	for _, name in runtime.listDir(dir) do
		local full = `{dir}/{name}`
		local rel = if prefix == "" then name else `{prefix}/{name}`
		if runtime.isDir(full) then
			collectLuauFiles(full, rel, out)
		elseif string.sub(name, -5) == ".luau" then
			table.insert(out, rel)
		end
	end
end

local function definesFunction(source: string, name: string): boolean
	for line in string.gmatch(source, "[^\r\n]+") do
		if
			string.match(line, `^%s*local%s+function%s+{name}%s*%(`)
			or string.match(line, `^%s*function%s+[%w_]+%.{name}%s*%(`)
			or string.match(line, `^%s*function%s+{name}%s*%(`)
		then
			return true
		end
	end
	return false
end

local function cleanupRuns(runsDir: string)
	if not runtime.isDir(runsDir) then
		return
	end
	for _, id in runtime.listDir(runsDir) do
		local dir = `{runsDir}/{id}`
		if runtime.isFile(`{dir}/run.json`) then
			local tree = workflow.read(dir).checkpoint.state.worktree
			if tree then
				pcall(workspace.removeWorktree, runtime :: any, tree, true)
			end
			local temp = `{runtime.tempDir()}/limen/{id}`
			if runtime.isDir(temp) then
				pcall(workspace.remove, runtime, temp)
			end
		end
	end
end

return function(report: Report)
	local srcFiles: { string } = {}
	collectLuauFiles(`{ROOT}/src`, "src", srcFiles)
	table.sort(srcFiles)

	-- 1. runBelongsToTarget, briefIdOf, and readRunView each have one home under src/.
	do
		local targets = { "runBelongsToTarget", "briefIdOf", "readRunView" }
		local homes: { [string]: { string } } = {}
		for _, fnName in targets do
			homes[fnName] = {}
		end
		for _, rel in srcFiles do
			local text = runtime.readFile(`{ROOT}/{rel}`)
			for _, fnName in targets do
				if definesFunction(text, fnName) then
					table.insert(homes[fnName], rel)
				end
			end
		end

		local coordText = runtime.readFile(`{ROOT}/src/coordinate/init.luau`)
		local indexText = runtime.readFile(`{ROOT}/src/docs/index.luau`)
		local allSingleHome = true
		local parts: { string } = {}
		for _, fnName in targets do
			local list = homes[fnName]
			if #list ~= 1 or list[1] ~= "src/runs/init.luau" then
				allSingleHome = false
			end
			table.insert(parts, `{fnName}=[{table.concat(list, ",")}]`)
		end
		local callersUseRuns = contains(coordText, 'require("@runs")') and contains(indexText, 'require("@runs")')
		report(
			allSingleHome and callersUseRuns,
			"runBelongsToTarget, briefIdOf, and readRunView are each defined in exactly one module under src/",
			table.concat(parts, "; ")
		)
	end

	-- 2. Plug placeholder expansion lives in one function used by check, status,
	--    import, launcher, and workflow sockets.
	do
		local docsPlugText = runtime.readFile(`{ROOT}/src/docs/plug.luau`)
		local gatesText = runtime.readFile(`{ROOT}/src/gates/init.luau`)
		local plugsText = runtime.readFile(`{ROOT}/src/schema/plugs.luau`)
		local loadText = runtime.readFile(`{ROOT}/src/schema/load.luau`)
		local reportText = runtime.readFile(`{ROOT}/src/harness/report.luau`)
		local workflowText = runtime.readFile(`{ROOT}/src/workflow/init.luau`)
		local wfValidateText = runtime.readFile(`{ROOT}/src/workflow/validate.luau`)

		local expandCallersOk = definesFunction(plugsText, "expand")
			and contains(docsPlugText, "schema.plugs.expand(")
			and contains(docsPlugText, '"status"')
			and contains(docsPlugText, '"import"')
			and contains(gatesText, "schema.plugs.expand(")
			and contains(gatesText, '"check"')
			and contains(loadText, "plugs.expand(")
			and contains(loadText, '"launcher"')
			and contains(reportText, "schema.plugs.expand(")
			and contains(reportText, '"launcher"')
			and contains(workflowText, "schema.plugs.expand(")
			and contains(workflowText, '"workflow"')
			and contains(wfValidateText, 'plugs.validate("workflow"')

		local noHandExpandedGsub = true
		local handExpandedFound: { string } = {}
		for _, pair in {
			{ file = "src/docs/plug.luau", text = docsPlugText },
			{ file = "src/gates/init.luau", text = gatesText },
			{ file = "src/schema/load.luau", text = loadText },
			{ file = "src/harness/report.luau", text = reportText },
			{ file = "src/workflow/init.luau", text = workflowText },
		} do
			for line in string.gmatch(pair.text, "[^\r\n]+") do
				if string.match(line, "^%s*%-%-") then
					continue
				end
				if contains(line, "string.gsub") then
					for _, ph in {
						'"{pack}"',
						'"{document}"',
						'"{index}"',
						'"{source}"',
						'"{output}"',
						'"{snapshot}"',
						'"{settings}"',
						'"{findings}"',
						'"{home}"',
						'"{limen}"',
					} do
						if contains(line, ph) then
							noHandExpandedGsub = false
							table.insert(handExpandedFound, `{pair.file}:{ph}`)
						end
					end
				end
			end
		end

		local statusOut = schema.plugs.expand(
			{ "lune", "run", "{pack}/s.luau", "{document}", "{index}" },
			{ pack = "/p", document = "/d", index = "/i" },
			"status"
		)
		local importOut = schema.plugs.expand(
			{ "lune", "run", "{pack}/i.luau", "{source}", "{output}" },
			{ pack = "/p", source = "/s", output = "/o" },
			"import"
		)
		local checkOut = schema.plugs.expand(
			{ "lune", "run", "{pack}/c.luau", "{snapshot}", "{settings}", "{findings}" },
			{ pack = "/p", snapshot = "/sn", settings = "/st", findings = "/f" },
			"check"
		)
		local launcherLoadOut = schema.plugs.expand(
			{ "lune", "run", "{pack}/report.luau", "{home}" },
			{ pack = "/p" },
			"launcher",
			{ partial = true }
		)
		local launcherRunOut = schema.plugs.expand(
			launcherLoadOut,
			{ home = "/h" },
			"launcher",
			{ partial = true }
		)
		local workflowOut = schema.plugs.expand(
			{ "lune", "run", "{limen}/plugs/plan.luau", "{snapshot}" },
			{ limen = "/j", snapshot = "/sn" },
			"workflow"
		)
		local expandsOk = table.concat(statusOut, " ") == "lune run /p/s.luau /d /i"
			and table.concat(importOut, " ") == "lune run /p/i.luau /s /o"
			and table.concat(checkOut, " ") == "lune run /p/c.luau /sn /st /f"
			and table.concat(launcherLoadOut, " ") == "lune run /p/report.luau {home}"
			and table.concat(launcherRunOut, " ") == "lune run /p/report.luau /h"
			and table.concat(workflowOut, " ") == "lune run /j/plugs/plan.luau /sn"

		report(
			expandCallersOk and noHandExpandedGsub and expandsOk,
			"placeholder expansion for plugs lives in one function used by check, status, import, launcher, and workflow sockets",
			`callers={tostring(expandCallersOk)}; noHandGsub={tostring(noHandExpandedGsub)}; hand=[{table.concat(handExpandedFound, ",")}]; expands={tostring(expandsOk)}`
		)
	end

	-- 3. Unknown placeholders in check, status, import, launcher, and workflow
	--    commands fail load/validation naming the socket and allowed set.
	do
		local base = scratch("plug-placeholders")

		-- 3a. Check plug with unknown placeholder (and cross-socket placeholder).
		local checkPack = `{base}/packs/bad-check`
		write(`{checkPack}/pack.json`, {
			id = "bad-check",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			checks = {
				{
					id = "lint",
					claim = "Lint passes",
					run = { "lune", "run", "{pack}/check.luau", "{bogus}" },
				},
			},
		})
		local loadedCheck, checkIssues = schema.load.pack(checkPack, { person = false })
		local checkMsg = table.concat(checkIssues, "; ")
		report(
			loadedCheck == nil
				and contains(checkMsg, "check")
				and contains(checkMsg, "{bogus}")
				and contains(checkMsg, "{pack}")
				and contains(checkMsg, "{snapshot}")
				and contains(checkMsg, "{settings}")
				and contains(checkMsg, "{findings}"),
			"an unknown placeholder in a check plug fails pack load naming the check socket and its allowed set",
			checkMsg
		)

		-- 3b. Status plug with unknown placeholder (and cross-socket placeholder).
		local statusPack = `{base}/packs/bad-status`
		write(`{statusPack}/pack.json`, {
			id = "bad-status",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { item = "kinds/item.json" },
		})
		write(`{statusPack}/kinds/item.json`, {
			version = "0.1.0",
			description = "An item",
			schema = {
				type = "object",
				properties = {
					title = { type = "string" },
				},
				required = { "title" },
			},
			sections = runtime.jsonArray({}),
			status = { "lune", "run", "{pack}/status.luau", "{snapshot}" },
		})
		local loadedStatus, statusIssues = schema.load.pack(statusPack, { person = false })
		local statusMsg = table.concat(statusIssues, "; ")
		report(
			loadedStatus == nil
				and contains(statusMsg, "status")
				and contains(statusMsg, "{snapshot}")
				and contains(statusMsg, "{pack}")
				and contains(statusMsg, "{document}")
				and contains(statusMsg, "{index}"),
			"an unknown placeholder in a status plug fails pack load naming the status socket and its allowed set",
			statusMsg
		)

		-- 3c. Import plug with unknown placeholder (and cross-socket placeholder).
		local importPack = `{base}/packs/bad-import`
		write(`{importPack}/pack.json`, {
			id = "bad-import",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			kinds = { item = "kinds/item.json" },
		})
		write(`{importPack}/kinds/item.json`, {
			version = "0.1.0",
			description = "An item",
			schema = {
				type = "object",
				properties = {
					title = { type = "string" },
				},
				required = { "title" },
			},
			sections = runtime.jsonArray({}),
			import = { "lune", "run", "{pack}/import.luau", "{document}" },
		})
		local loadedImport, importIssues = schema.load.pack(importPack, { person = false })
		local importMsg = table.concat(importIssues, "; ")
		report(
			loadedImport == nil
				and contains(importMsg, "import")
				and contains(importMsg, "{document}")
				and contains(importMsg, "{pack}")
				and contains(importMsg, "{source}")
				and contains(importMsg, "{output}"),
			"an unknown placeholder in an import plug fails pack load naming the import socket and its allowed set",
			importMsg
		)

		-- 3d. Launcher reader/report with unknown placeholder.
		local launcherPack = `{base}/packs/bad-launcher`
		write(`{launcherPack}/pack.json`, {
			id = "bad-launcher",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			launchers = { ["bad-launcher"] = "launchers/bad-launcher.json" },
		})
		write(`{launcherPack}/launchers/bad-launcher.json`, {
			id = "bad-launcher",
			command = { "echo", "{prompt}" },
			spend = false,
			report = { "lune", "run", "{pack}/report.luau", "{bogus}" },
		})
		local loadedLauncher, launcherIssues = schema.load.pack(launcherPack, { person = false })
		local launcherMsg = table.concat(launcherIssues, "; ")
		report(
			loadedLauncher == nil
				and contains(launcherMsg, "launcher")
				and contains(launcherMsg, "{bogus}")
				and contains(launcherMsg, "{pack}")
				and contains(launcherMsg, "{prompt}")
				and contains(launcherMsg, "{model}")
				and contains(launcherMsg, "{seconds}")
				and contains(launcherMsg, "{home}"),
			"an unknown placeholder in a launcher command fails pack load naming the launcher socket and its allowed set",
			launcherMsg
		)

		-- 3e. Workflow gate command with unknown placeholder.
		local _, wfIssues = workflow.validate({
			id = "bad-gate-placeholder",
			version = "0.1.0",
			start = "check",
			nodes = {
				{ id = "check", kind = "gate", run = { "lune", "run", "{limen}/plugs/plan.luau", "{pack}" } },
			},
		}, nil, ROOT)
		local wfMsg = table.concat(wfIssues, "; ")
		report(
			#wfIssues > 0
				and contains(wfMsg, "workflow")
				and contains(wfMsg, "{pack}")
				and contains(wfMsg, "{limen}")
				and contains(wfMsg, "{snapshot}"),
			"an unknown placeholder in a workflow gate command fails workflow validation naming the workflow socket and its allowed set",
			wfMsg
		)

		workspace.remove(runtime, base)
	end

	-- 3.5. Pack staging, packOptionsFor, targetForDir, and workspace path/git
	--      helpers each live in exactly one module and are used by every former caller.
	do
		local function homesOf(fnName: string): { string }
			local list: { string } = {}
			for _, rel in srcFiles do
				local text = runtime.readFile(`{ROOT}/{rel}`)
				if definesFunction(text, fnName) then
					table.insert(list, rel)
				end
			end
			return list
		end

		-- Mechanism 1: pack and @limen helper API staging.
		local stagingFns = {
			"copyPackTree",
			"ancestorLuaurc",
			"luaurcHasLimen",
			"packMentionsLimenAlias",
			"packStager",
		}
		local stagingSingle = true
		local stagingParts: { string } = {}
		for _, fnName in stagingFns do
			local list = homesOf(fnName)
			if #list ~= 1 or list[1] ~= "src/schema/plugs.luau" then
				stagingSingle = false
			end
			table.insert(stagingParts, `{fnName}=[{table.concat(list, ",")}]`)
		end
		local oldPackDirFor = homesOf("packDirFor")
		local oldPackDirForCheck = homesOf("packDirForCheck")
		local docsPlugText = runtime.readFile(`{ROOT}/src/docs/plug.luau`)
		local gatesText = runtime.readFile(`{ROOT}/src/gates/init.luau`)
		local stagingCallers = contains(docsPlugText, "schema.plugs.packStager(")
			and contains(gatesText, "schema.plugs.packStager(")
		report(
			stagingSingle and #oldPackDirFor == 0 and #oldPackDirForCheck == 0 and stagingCallers,
			"pack and @limen helper API staging lives in src/schema/plugs.luau and is used by docs/plug and gates",
			`{table.concat(stagingParts, "; ")}; packDirFor=[{table.concat(oldPackDirFor, ",")}]; packDirForCheck=[{table.concat(oldPackDirForCheck, ",")}]; callers={tostring(stagingCallers)}`
		)

		-- Mechanism 2: packOptionsFor.
		local packOptsHomes = homesOf("packOptionsFor")
		local docsInitText = runtime.readFile(`{ROOT}/src/docs/init.luau`)
		local coordWsText = runtime.readFile(`{ROOT}/src/coordinate/workspace.luau`)
		local limenCliText = runtime.readFile(`{ROOT}/limen.luau`)
		local packOptsCallers = contains(docsInitText, "schema.load.packOptionsFor(")
			and contains(coordWsText, "schema.load.packOptionsFor(")
			and contains(limenCliText, "schema.load.packOptionsFor(")
		local seatedOpts = schema.load.packOptionsFor("/proj/.limen/limen.json", "/limen", "/cli", false)
		local centralOpts = schema.load.packOptionsFor("/work/targets/app.json", "/limen", "/cli", false)
		local packOptsBehavior = seatedOpts.root == "/limen"
			and seatedOpts.packs == "/limen/packs"
			and centralOpts.root == "/work"
			and centralOpts.packs == "/limen/packs"
		report(
			#packOptsHomes == 1
				and packOptsHomes[1] == "src/schema/load.luau"
				and packOptsCallers
				and packOptsBehavior,
			"packOptionsFor is defined in exactly one module (src/schema/load.luau) and used by docs, coordinate/workspace, and limen CLI",
			`homes=[{table.concat(packOptsHomes, ",")}]; callers={tostring(packOptsCallers)}; behavior={tostring(packOptsBehavior)}`
		)

		-- Mechanism 3: targetForDir.
		local targetDirHomes = homesOf("targetForDir")
		local oldResolveSingle = homesOf("resolveSingleTarget")
		local runsText = runtime.readFile(`{ROOT}/src/runs/init.luau`)
		local coordText = runtime.readFile(`{ROOT}/src/coordinate/init.luau`)
		local targetDirCallers = contains(runsText, "schema.load.targetForDir(")
			and contains(coordText, "schema.load.targetForDir(")
		report(
			#targetDirHomes == 1
				and targetDirHomes[1] == "src/schema/load.luau"
				and #oldResolveSingle == 0
				and targetDirCallers,
			"targetForDir is defined in exactly one module (src/schema/load.luau) and used by runs and coordinate",
			`homes=[{table.concat(targetDirHomes, ",")}]; resolveSingleTarget=[{table.concat(oldResolveSingle, ",")}]; callers={tostring(targetDirCallers)}`
		)

		-- Mechanism 4: pathKey, shortRef, and git.
		local pathKeyHomes = homesOf("pathKey")
		local shortRefHomes = homesOf("shortRef")
		local wsText = runtime.readFile(`{ROOT}/src/workspace/init.luau`)
		local docsIndexText = runtime.readFile(`{ROOT}/src/docs/index.luau`)
		local docsImportText = runtime.readFile(`{ROOT}/src/docs/import.luau`)
		local catalogText = runtime.readFile(`{ROOT}/src/catalog/init.luau`)
		local gitNotInFormer = not definesFunction(runsText, "git")
			and not definesFunction(coordText, "git")
			and definesFunction(wsText, "git")
		local helperCallers = contains(runsText, "workspace.pathKey(")
			and contains(runsText, "workspace.shortRef(")
			and contains(runsText, "workspace.git(")
			and contains(coordText, "workspace.shortRef(")
			and contains(coordText, "workspace.git(")
			and contains(docsIndexText, "workspace.pathKey(")
			and contains(docsImportText, "workspace.pathKey(")
			and contains(catalogText, "workspace.pathKey(")
		local helperBehavior = workspace.pathKey("C:\\Foo\\Bar/") == "c:/foo/bar"
			and workspace.shortRef("refs/heads/main") == "main"
			and workspace.shortRef("refs/remotes/origin/main") == "origin/main"
			and workspace.shortRef("HEAD") == "HEAD"
		report(
			#pathKeyHomes == 1
				and pathKeyHomes[1] == "src/workspace/init.luau"
				and #shortRefHomes == 1
				and shortRefHomes[1] == "src/workspace/init.luau"
				and gitNotInFormer
				and helperCallers
				and helperBehavior,
			"pathKey, shortRef, and git live in src/workspace/init.luau and are used by runs, coordinate, docs, and catalog",
			`pathKey=[{table.concat(pathKeyHomes, ",")}]; shortRef=[{table.concat(shortRefHomes, ",")}]; gitOk={tostring(gitNotInFormer)}; callers={tostring(helperCallers)}; behavior={tostring(helperBehavior)}`
		)
	end

	-- 4. A fixture target whose local pack extends a pack declaring a guide and
	--    replaces that pack's role embeds the guide in the replacing role's
	--    packet exactly once (in layer order, before seated guides, and without
	--    duplicating if the extended pack is seated again).
	do
		local base = scratch("pack-guides-replace")
		local limenRoot = `{base}/limen-root`
		local repo = `{base}/sample-app`
		workspace.makeDirs(runtime :: any, `{limenRoot}/targets`)
		fixtures.copyTree(`{ROOT}/packs/base`, `{limenRoot}/packs/base`)
		fixtures.copyTree(`{ROOT}/schemas`, `{limenRoot}/schemas`)

		-- Parent pack extending base: declares two guides and a `builder` role.
		local parentDir = `{limenRoot}/packs/parent-lib`
		write(`{parentDir}/pack.json`, {
			id = "parent-lib",
			version = "0.1.0",
			extends = { "base@0.2.0" },
			roles = { "roles/builder.json" },
			guides = {
				{ id = "parent-rule", path = "guides/parent-rule.md", claim = "Follow the parent pack rule." },
				{ id = "shared-rule", path = "guides/shared-parent.md", claim = "Parent shared rule." },
			},
		})
		write(`{parentDir}/roles/builder.json`, {
			id = "builder",
			label = "parent builder",
			audience = "parent builders",
			owns = { ["sample-app"] = { "src/**" } },
			reads = {
				targets = { ["sample-app"] = { "src/**" } },
				pack = { "roles/builder.json" },
			},
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = {},
		})
		write(`{parentDir}/guides/parent-rule.md`, "# Parent Rule\n\nPARENT-RULE-MARKER-9a2: always inspect shared modules first.\n")
		write(`{parentDir}/guides/shared-parent.md`, "# Shared Parent\n\nLOWER-SHARED-MARKER-111 should be overridden.\n")

		-- Extra seated pack declaring one guide of its own.
		local extraDir = `{limenRoot}/packs/extra-seat`
		write(`{extraDir}/pack.json`, {
			id = "extra-seat",
			version = "0.1.0",
			extends = runtime.jsonArray({}),
			roles = runtime.jsonArray({}),
			guides = {
				{ id = "seat-rule", path = "guides/seat-rule.md", claim = "Follow the seated rule." },
			},
		})
		write(`{extraDir}/guides/seat-rule.md`, "# Seat Rule\n\nSEATED-EXTRA-MARKER-777.\n")

		-- Fixture repository with local pack extending parent-lib, removing and
		-- replacing parent-lib's `builder` role, overriding `shared-rule`, and
		-- also seating both `limen/parent-lib` (already in its layers!) and `limen/extra-seat`.
		write(`{repo}/.gitignore`, ".limen/\n.artifacts/\n")
		write(`{repo}/src/hello.txt`, "hello\n")
		write(`{repo}/docs/guide.md`, "# Guide\n\nHello.\n")
		write(`{repo}/build.luau`, 'print("BUILD-OK")\n')
		write(`{repo}/README.md`, "# Sample App\n")
		git(repo, { "init", "-q", "-b", "main" })
		git(repo, { "config", "user.name", "Fixture" })
		git(repo, { "config", "user.email", "fixture@example.invalid" })
		git(repo, { "add", "." })
		git(repo, { "commit", "-q", "-m", "feat: add sample app" })

		local localPackDir = `{repo}/.limen/packs/local-app`
		write(`{localPackDir}/pack.json`, {
			id = "local-app",
			version = "0.1.0",
			extends = { "parent-lib@0.1.0" },
			remove = { roles = { "builder", "engineer" } },
			roles = { "roles/app-builder.json", "roles/technical-writer.json" },
			guides = {
				{ id = "shared-rule", path = "guides/shared-local.md", claim = "Local shared rule." },
				{ id = "local-rule", path = "guides/local-rule.md", claim = "Follow the local rule." },
			},
		})
		write(`{localPackDir}/roles/app-builder.json`, {
			id = "app-builder",
			label = "local replacing builder",
			audience = "local builders",
			owns = { ["sample-app"] = { ".gitignore", "src/**", "build.luau" } },
			reads = {
				targets = { ["sample-app"] = { ".gitignore", "src/**", "build.luau", "docs/**", "README.md" } },
				pack = { "roles/app-builder.json" },
			},
			forbids = { paths = {}, vocabulary = runtime.jsonArray({}) },
			exposes = { ["sample-app"] = { "build.luau" } },
		})
		write(`{localPackDir}/roles/technical-writer.json`, {
			id = "technical-writer",
			owns = { ["sample-app"] = { "docs/**", "README.md" } },
			reads = {
				targets = { ["sample-app"] = { "docs/**", "README.md" } },
				pack = { "roles/technical-writer.json" },
			},
			forbids = { paths = { ["sample-app"] = { "src/**" } }, vocabulary = {} },
			exposes = { ["sample-app"] = { "docs/**", "README.md" } },
		})
		write(`{localPackDir}/guides/shared-local.md`, "# Shared Local\n\nHIGHER-SHARED-MARKER-222 wins.\n")
		write(`{localPackDir}/guides/local-rule.md`, "# Local Rule\n\nLOCAL-RULE-MARKER-555.\n")

		write(`{repo}/.limen/limen.json`, {
			id = "sample-app",
			pack = "./packs/local-app",
			worktrees = "../{id}-runs",
			seats = {
				["limen/parent-lib"] = { version = "0.1.0", settings = {} },
				["limen/base"] = { version = "0.2.0", settings = {} },
				["limen/extra-seat"] = { version = "0.1.0", settings = {} },
			},
		})

		local briefText = runtime.readFile(`{fixtures.DIR}/brief.md`)
		briefText = (string.gsub(briefText, "\ntarget: example", "\ntarget: sample-app", 1))
		briefText = (string.gsub(briefText, "\nrole: engineer", "\nrole: app-builder", 1))
		local briefFile = `{repo}/.artifacts/briefs/queued/say-hello.md`
		write(briefFile, briefText)

		local wfFile = `{base}/replace-role.json`
		write(wfFile, {
			extends = fixtures.SPRINT,
			remove = { "setup", "preflight", "commands", "comments", "plan", "condense", "clearance", "anchors", "document", "document-paths", "document-plan", "commit-docs", "commit-rules" },
			patch = {
				worktree = { next = "implement" },
				implement = { role = "app-builder", retries = 0, checks = { "ownership", "paths" } },
				commit = { next = "review" },
			},
		})

		local impl = shared.registry()
		local runsDir = `{base}/runs`
		local prevPerson = schema.person.chosen()
		local okRun, errRun = pcall(function()
			schema.person.use(nil)
			local created = workflow.create({
				file = wfFile,
				root = limenRoot,
				runs = runsDir,
				inputs = { brief = briefFile },
				policy = "interactive",
				implementations = impl,
			})
			workflow.resume({ dir = created.dir, implementations = impl })
			local packetFile = `{created.dir}/packets/implement-1.md`
			if not runtime.isFile(packetFile) then
				local view = workflow.read(created.dir)
				local last = view.records[#view.records]
				error(`packet not opened (status={view.checkpoint.status}; last={if last then `{last.id}:{last.status}:{last.summary}` else "none"})`, 0)
			end
			local packetMd = runtime.readFile(packetFile)
			local packetData = runtime.jsonDecode(runtime.readFile(`{created.dir}/packets/implement-1.json`)) :: any

			local parentCount = countOccurrences(packetMd, "PARENT-RULE-MARKER-9a2")
			local reuseCount = countOccurrences(packetMd, EXPECTED_REUSE)
			local higherSharedCount = countOccurrences(packetMd, "HIGHER-SHARED-MARKER-222")
			local lowerSharedCount = countOccurrences(packetMd, "LOWER-SHARED-MARKER-111")
			local localCount = countOccurrences(packetMd, "LOCAL-RULE-MARKER-555")
			local seatedCount = countOccurrences(packetMd, "SEATED-EXTRA-MARKER-777")

			local pReuse = string.find(packetMd, "\n### base/reuse\n", 1, true)
			local pParent = string.find(packetMd, "\n### parent-lib/parent-rule\n", 1, true)
			local pShared = string.find(packetMd, "\n### local-app/shared-rule\n", 1, true)
			local pLocal = string.find(packetMd, "\n### local-app/local-rule\n", 1, true)
			local pSeated = string.find(packetMd, "\n### extra-seat/seat-rule\n", 1, true)
			local orderOk = pReuse ~= nil
				and pParent ~= nil
				and pShared ~= nil
				and pLocal ~= nil
				and pSeated ~= nil
				and pReuse < pParent
				and pParent < pShared
				and pShared < pLocal
				and pLocal < pSeated

			report(
				packetData.role == "app-builder"
					and packetData.label == "local replacing builder"
					and parentCount == 1
					and reuseCount == 1
					and higherSharedCount == 1
					and lowerSharedCount == 0
					and localCount == 1
					and seatedCount == 1
					and orderOk
					and agent.render(packetData) == packetMd,
				"a local pack extending a pack with a guide and replacing its role embeds the guide once, in layer order before seated guides, without duplicating re-seated packs",
				`parent={parentCount}; reuse={reuseCount}; higherShared={higherSharedCount}; lowerShared={lowerSharedCount}; local={localCount}; seated={seatedCount}; orderOk={tostring(orderOk)}`
			)
		end)
		schema.person.use(prevPerson)
		cleanupRuns(runsDir)
		workspace.remove(runtime, base)
		if not okRun then
			report(false, "pack guide replacement fixture completed without error", tostring(errRun))
		end
	end

	-- 5. Base's reuse guide exists with exact text and appears in an engineer packet.
	do
		local reuseFile = `{ROOT}/packs/base/guides/reuse.md`
		local rawReuse = if runtime.isFile(reuseFile)
			then string.gsub(string.gsub(runtime.readFile(reuseFile), "\r\n", "\n"), "\n+$", "")
			else ""
		local f = fixtures.new(nil)
		local wfFile = shared.implementOnlyWorkflow(f, { implement = { checks = { "ownership", "paths" } } }, nil, { "plan" })
		local impl = shared.registry()
		local started = shared.start(f, "interactive", wfFile, impl)
		local packetMd = runtime.readFile(`{started.dir}/packets/implement-1.md`)
		local reuseOccurrences = countOccurrences(packetMd, EXPECTED_REUSE)
		report(
			rawReuse == EXPECTED_REUSE
				and contains(packetMd, "\n### base/reuse\n")
				and reuseOccurrences == 1,
			"base's reuse guide matches verbatim and appears in an engineer packet",
			`fileMatches={tostring(rawReuse == EXPECTED_REUSE)}; occurrences={reuseOccurrences}`
		)
		cleanupRuns(`{f.base}/runs`)
		workspace.remove(runtime, f.base)
	end
end
