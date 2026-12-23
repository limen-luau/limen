--!strict
-- Transitive sourced extends: `limen install` follows `pack.extends` through
-- fetched packs at their pinned tags, records every installed pack in sorted
-- order in `.limen/limen.lock`, deduplicates shared packs, and refuses version
-- conflicts, missing sources, and cycles without touching an earlier install.
--
-- Run from tests/run or tests/only install-extends.

local fixtures = require("./fixtures/sprint/fixture")
local runtime = require("@runtime")
local schema = require("@schema")
local workspace = require("@workspace")

type Report = (ok: boolean, label: string, detail: string) -> ()

local ROOT = fixtures.ROOT
local git = fixtures.git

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

local function trim(text: string): string
	return (string.gsub(text, "%s+$", ""))
end

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function limen(args: { string }, cwd: string?): runtime.RunResult
	local argv = { "run", `{ROOT}/limen.luau` }
	table.move(args, 1, #args, #argv + 1, argv)
	return runtime.run(runtime.executable, argv, { cwd = cwd or ROOT, env = { LIMEN_PERSON = "" } })
end

local function commitAll(repo: string, message: string): string
	git(repo, { "add", "." })
	git(repo, { "commit", "-q", "-m", message })
	return trim(git(repo, { "rev-parse", "HEAD" }).stdout)
end

local function initRepo(dir: string)
	workspace.makeDirs(runtime :: any, dir)
	git(dir, { "init", "-q", "-b", "main" })
	git(dir, { "config", "user.name", "Fixture" })
	git(dir, { "config", "user.email", "fixture@example.invalid" })
end

local function releasePack(
	dir: string,
	id: string,
	version: string,
	extends: { string },
	extraFiles: { [string]: unknown }?,
	policies: { [string]: string }?
): string
	if not runtime.isDir(`{dir}/.git`) then
		initRepo(dir)
	end
	local manifest: { [string]: unknown } = {
		id = id,
		version = version,
		extends = runtime.jsonArray(extends),
		roles = runtime.jsonArray({}),
	}
	if policies then
		manifest.policies = policies
	end
	write(`{dir}/pack.json`, manifest)
	if extraFiles then
		for rel, content in extraFiles do
			write(`{dir}/{rel}`, content)
		end
	end
	local sha = commitAll(dir, `feat: release {id} {version}`)
	git(dir, { "tag", `v{version}` })
	return sha
end

local function writeTargetRepo(repo: string)
	write(`{repo}/src/hello.txt`, "hello\n")
	write(`{repo}/docs/guide.md`, "# Guide\n")
	initRepo(repo)
	commitAll(repo, "feat: add sample target")
	write(`{repo}/.git/info/exclude`, ".limen/\n")
end

local function writeLocalPack(repo: string, extends: { string }, packGuides: { string }?)
	local packDir = `{repo}/.limen/packs/sample`
	local guides = { "roles/engineer.json" }
	for _, guide in packGuides or {} do
		table.insert(guides, guide)
	end
	write(`{packDir}/pack.json`, {
		id = "sample",
		version = "0.1.0",
		extends = runtime.jsonArray(extends),
		roles = { "roles/engineer.json", "roles/technical-writer.json" },
	})
	write(`{packDir}/roles/engineer.json`, {
		id = "engineer",
		owns = { sample = { "src/**" } },
		reads = {
			targets = { sample = { "src/**", "docs/**" } },
			pack = guides,
		},
	})
	write(`{packDir}/roles/technical-writer.json`, {
		id = "technical-writer",
		owns = { sample = { "docs/**" } },
		reads = {
			targets = { sample = { "docs/**" } },
			pack = { "roles/technical-writer.json" },
		},
		forbids = { paths = { sample = { "src/**" } }, vocabulary = runtime.jsonArray({}) },
		exposes = { sample = { "docs/**" } },
	})
end

local function writeTarget(repo: string, pack: string, sources: { [string]: string })
	write(`{repo}/.limen/limen.json`, {
		id = "sample",
		pack = pack,
		sources = sources,
	})
end

return function(report: Report)
	local base = scratch("install-extends")
	local okRun, errRun = pcall(function()
		local repos = `{base}/repos`
		local bottomRepo = `{repos}/bottom`
		local middleRepo = `{repos}/middle`
		local topRepo = `{repos}/top`
		local leftRepo = `{repos}/left`
		local rightRepo = `{repos}/right`
		local conflictRightRepo = `{repos}/conflict-right`
		local conflictTopRepo = `{repos}/conflict-top`
		local cycleARepo = `{repos}/cycle-a`
		local cycleBRepo = `{repos}/cycle-b`

		-- Three-layer chain: top -> middle@0.1.0 -> bottom@0.1.0 -> base@0.2.0.
		local bottom010 = releasePack(bottomRepo, "bottom", "0.1.0", { "base@0.2.0" }, {
			["guides/bottom.md"] = "# Bottom\n\nVersion 0.1.0.\n",
			["policies/commits.json"] = {
				id = "commits",
				version = "0.1.0",
				source = "bottom",
				rules = { { id = "header-length", max = 90 } },
			},
		}, { commits = "policies/commits.json" })
		releasePack(bottomRepo, "bottom", "0.2.0", { "base@0.2.0" }, {
			["guides/bottom.md"] = "# Bottom\n\nVersion 0.2.0.\n",
		}, { commits = "policies/commits.json" })

		local middle010 = releasePack(middleRepo, "middle", "0.1.0", { "bottom@0.1.0" }, {
			["guides/middle.md"] = "# Middle\n\nVersion 0.1.0.\n",
			["policies/commits.json"] = {
				id = "commits",
				version = "0.1.0",
				source = "middle",
				rules = { { id = "header-length", max = 80 } },
			},
		}, { commits = "policies/commits.json" })

		local top010 = releasePack(topRepo, "top", "0.1.0", { "middle@0.1.0" }, {
			["guides/top.md"] = "# Top\n\nVersion 0.1.0.\n",
		})
		-- Move top's working copy past v0.1.0 to an untagged commit extending an
		-- absent pack; install must read pack.json at tag v0.1.0, not main.
		write(`{topRepo}/pack.json`, {
			id = "top",
			version = "0.1.0",
			extends = { "untagged-working-copy@0.9.9" },
			roles = runtime.jsonArray({}),
		})
		commitAll(topRepo, "chore: untagged working copy change")

		local left010 = releasePack(leftRepo, "left", "0.1.0", { "bottom@0.1.0" })
		local right010 = releasePack(rightRepo, "right", "0.1.0", { "bottom@0.1.0" })
		releasePack(conflictRightRepo, "conflict-right", "0.1.0", { "bottom@0.2.0" })
		releasePack(conflictTopRepo, "conflict-top", "0.1.0", { "left@0.1.0", "conflict-right@0.1.0" })
		releasePack(cycleARepo, "cycle-a", "0.1.0", { "cycle-b@0.1.0" })
		releasePack(cycleBRepo, "cycle-b", "0.1.0", { "cycle-a@0.1.0" })

		-- 1. Target extends only top@0.1.0 with all three in sources: install writes
		--    top, middle, and bottom into .limen/local/packs/ and limen.lock, and validate passes.
		local repo = `{base}/sample-project`
		writeTargetRepo(repo)
		writeLocalPack(repo, { "top@0.1.0" }, { "guides/top.md", "guides/middle.md", "guides/bottom.md" })
		local chainSources = {
			top = "../../repos/top",
			middle = "../../repos/middle",
			bottom = "../../repos/bottom",
		}
		writeTarget(repo, "./packs/sample", chainSources)

		local inst = limen({ "install", repo })
		local instOut = trim(inst.stdout .. inst.stderr)
		local lockFile = `{repo}/.limen/limen.lock`
		local lockData = if runtime.isFile(lockFile) then runtime.jsonDecode(runtime.readFile(lockFile)) :: any else nil
		local packs = if lockData and typeof(lockData.packs) == "table" then lockData.packs else {}
		local repoStatus = trim(git(repo, { "status", "--porcelain" }).stdout)

		local expectedChainCommits: { [string]: string } = { top = top010, middle = middle010, bottom = bottom010 }
		local allInstalled = true
		for id, expectedCommit in expectedChainCommits do
			local dir = `{repo}/.limen/local/packs/{id}`
			local entry = packs[id]
			if
				not runtime.isFile(`{dir}/pack.json`)
				or runtime.isDir(`{dir}/.git`)
				or entry == nil
				or entry.id ~= id
				or entry.version ~= "0.1.0"
				or entry.source ~= chainSources[id]
				or entry.commit ~= expectedCommit
				or entry.sha256 ~= schema.install.hashTree(dir)
			then
				allInstalled = false
			end
		end

		report(
			inst.ok and allInstalled and repoStatus == "",
			"limen install fetches top, middle, and bottom from pinned tags into .limen/local/packs/ and records all three in limen.lock",
			`ok={tostring(inst.ok)}; status={string.format("%q", repoStatus)}; out={instOut}`
		)

		local val = limen({ "validate", repo })
		local targetObj = schema.load.target(`{repo}/.limen/limen.json`) :: schema.Target
		local loaded, loadIssues = schema.load.packFor(targetObj, {
			root = ROOT,
			targetFile = `{repo}/.limen/limen.json`,
			person = false,
		})
		local layerOrder = {}
		local originsOk = loaded ~= nil
		if loaded then
			for _, layer in loaded.layers do
				table.insert(layerOrder, layer.id)
			end
			local expectedCommits = { bottom = bottom010, middle = middle010, top = top010 }
			for _, layer in loaded.layers do
				local wantCommit = expectedCommits[layer.id]
				if wantCommit and (layer.commit ~= wantCommit or layer.source ~= chainSources[layer.id]) then
					originsOk = false
				end
			end
		end
		report(
			val.ok
				and contains(val.stdout, "target sample is valid")
				and table.concat(layerOrder, ",") == "base,bottom,middle,top,sample"
				and originsOk,
			"limen validate passes and composes base -> bottom -> middle -> top -> sample with provenance on each sourced layer",
			if loaded then `layers={table.concat(layerOrder, ",")}` else table.concat(loadIssues, "; ")
		)

		-- Tampering with a transitive installed pack is caught offline by validate.
		local lockBefore = runtime.readFile(lockFile)
		local bottomGuide = `{repo}/.limen/local/packs/bottom/guides/bottom.md`
		write(bottomGuide, "# Tampered\n")
		local tamperVal = limen({ "validate", repo })
		local tamperOut = trim(tamperVal.stdout .. tamperVal.stderr)
		local _, tamperIssues = schema.load.packFor(targetObj, {
			root = ROOT,
			targetFile = `{repo}/.limen/limen.json`,
			person = false,
		})
		local reinstall = limen({ "install", repo })
		report(
			not tamperVal.ok
				and contains(tamperOut, "bottom@0.1.0")
				and contains(tamperOut, "limen install")
				and #tamperIssues == 1
				and reinstall.ok,
			"editing a transitively installed pack fails offline validation with one line until reinstalled",
			tamperOut
		)

		-- 2. Diamond dependency at the same version installs the shared pack once,
		--    and the lock content does not depend on extends ordering.
		local diamondA = `{base}/diamond-a`
		local diamondB = `{base}/diamond-b`
		local diamondSources = {
			left = "../../repos/left",
			right = "../../repos/right",
			bottom = "../../repos/bottom",
		}
		writeTargetRepo(diamondA)
		writeLocalPack(diamondA, { "left@0.1.0", "right@0.1.0" })
		writeTarget(diamondA, "./packs/sample", diamondSources)

		writeTargetRepo(diamondB)
		writeLocalPack(diamondB, { "right@0.1.0", "left@0.1.0" })
		writeTarget(diamondB, "./packs/sample", diamondSources)

		local instA = limen({ "install", diamondA })
		local instB = limen({ "install", diamondB })
		local valA = limen({ "validate", diamondA })
		local lockA = if runtime.isFile(`{diamondA}/.limen/limen.lock`) then runtime.readFile(`{diamondA}/.limen/limen.lock`) else ""
		local lockB = if runtime.isFile(`{diamondB}/.limen/limen.lock`) then runtime.readFile(`{diamondB}/.limen/limen.lock`) else ""
		local decodedA = if lockA ~= "" then runtime.jsonDecode(lockA) :: any else nil
		report(
			instA.ok
				and instB.ok
				and valA.ok
				and lockA ~= ""
				and lockA == lockB
				and decodedA ~= nil
				and decodedA.packs.bottom.commit == bottom010
				and decodedA.packs.left.commit == left010
				and decodedA.packs.right.commit == right010,
			"a pack extended by two others at the same version installs once with order-independent lock content",
			`instA={tostring(instA.ok)}; instB={tostring(instB.ok)}; sameLock={tostring(lockA == lockB)}`
		)

		-- 3. Conflicting versions deep in the chain are refused naming both versions
		--    and who wants each, leaving earlier install and lock untouched.
		writeLocalPack(repo, { "conflict-top@0.1.0" })
		writeTarget(repo, "./packs/sample", {
			["conflict-top"] = "../../repos/conflict-top",
			left = "../../repos/left",
			["conflict-right"] = "../../repos/conflict-right",
			bottom = "../../repos/bottom",
		})
		local conflictRes = limen({ "install", repo })
		local conflictOut = trim(conflictRes.stdout .. conflictRes.stderr)
		report(
			not conflictRes.ok
				and contains(conflictOut, "bottom")
				and contains(conflictOut, "0.1.0")
				and contains(conflictOut, "0.2.0")
				and contains(conflictOut, "left@0.1.0")
				and contains(conflictOut, "conflict-right@0.1.0")
				and runtime.readFile(lockFile) == lockBefore,
			"a version conflict deep in the chain is refused naming both versions and who wants each",
			conflictOut
		)

		-- 4. A pack extended but absent from sources and not bundled is refused
		--    naming the extending pack and the missing id.
		writeLocalPack(repo, { "top@0.1.0" })
		writeTarget(repo, "./packs/sample", {
			top = "../../repos/top",
			middle = "../../repos/middle",
		})
		local missingRes = limen({ "install", repo })
		local missingOut = trim(missingRes.stdout .. missingRes.stderr)
		report(
			not missingRes.ok
				and contains(missingOut, "middle@0.1.0")
				and contains(missingOut, "bottom")
				and runtime.readFile(lockFile) == lockBefore,
			"a pack extended but absent from sources and not bundled is refused naming the extending pack and missing id",
			missingOut
		)

		-- 5. A cycle in extends is refused instead of looping, leaving earlier lock untouched.
		writeLocalPack(repo, { "cycle-a@0.1.0" })
		writeTarget(repo, "./packs/sample", {
			["cycle-a"] = "../../repos/cycle-a",
			["cycle-b"] = "../../repos/cycle-b",
		})
		local cycleRes = limen({ "install", repo })
		local cycleOut = trim(cycleRes.stdout .. cycleRes.stderr)
		report(
			not cycleRes.ok
				and contains(cycleOut, "cycle")
				and contains(cycleOut, "cycle-a")
				and contains(cycleOut, "cycle-b")
				and runtime.readFile(lockFile) == lockBefore,
			"a cycle in sourced extends is refused without looping",
			cycleOut
		)

		-- 6. Direct target.pack (not local ./) also installs and loads transitive sourced extends.
		local directRepo = `{base}/direct-project`
		writeTargetRepo(directRepo)
		writeTarget(directRepo, "top@0.1.0", chainSources)
		local directInst = limen({ "install", directRepo })
		local directTarget = schema.load.target(`{directRepo}/.limen/limen.json`) :: schema.Target
		local directLoaded, directIssues = schema.load.packFor(directTarget, {
			root = ROOT,
			targetFile = `{directRepo}/.limen/limen.json`,
			person = false,
		})
		local directLayers = {}
		if directLoaded then
			for _, layer in directLoaded.layers do
				table.insert(directLayers, layer.id)
			end
		end
		report(
			directInst.ok
				and directLoaded ~= nil
				and table.concat(directLayers, ",") == "base,bottom,middle,top",
			"direct sourced target.pack installs and resolves transitive sourced extends offline",
			if directLoaded then `layers={table.concat(directLayers, ",")}` else table.concat(directIssues, "; ")
		)
	end)

	pcall(workspace.remove, runtime, base)
	if not okRun then
		report(false, "install-extends test completed without error", tostring(errRun))
	end
end
