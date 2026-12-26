--!strict
-- Agreement between published JSON Schemas and Luau runtime validators:
--
--   * every file of each format in the repository and under tests/fixtures/invalid/
--     gets the same accept/refuse verdict from the schema and Luau validator;
--   * boundary edge cases verify rules shared by both (paths, globs, empty tables,
--     mutually exclusive fields, partial roles, launcher arguments);
--   * rules only Luau enforces (cross-field or cross-file) are listed by name
--     with a witness that the schema accepts and Luau refuses;
--   * an every-field fixture per format holds every field the Luau type declares
--     and passes both validator and schema, adding an undeclared field fails, and
--     removing each schema-required field (at every level) is refused by both
--     while removing any optional property gets the same verdict.
--
-- Run from tests/run or tests/only agreement.

local commitRules = require("@conventions/commits")
local runtime = require("@runtime")
local schema = require("@schema")
local work = require("@work")
local workflow = require("@workflow")
local workflowOverride = require("@workflow/override")
local workflowResolve = require("@workflow/resolve")

type Report = (ok: boolean, label: string, detail: string) -> ()

type Case = {
	label: string,
	value: unknown,
	-- Optional field paths whose omission intentionally triggers a declared Luau-only rule.
	luauOnlyOmissions: { [string]: string }?,
}

type LuauOnlyRule = {
	name: string,
	why: string,
	file: string?,
	value: unknown?,
	-- When true, `file` diverges on the format's own single-file validator.
	singleFileGap: boolean?,
	luauRefuses: (() -> (boolean, string))?,
}

type Format = {
	name: string,
	schema: string,
	pointer: string?,
	validate: (value: unknown, path: string?) -> (any?, { string }),
	files: () -> { string },
	cases: (() -> { Case })?,
	everyFields: { Case },
	luauOnly: { LuauOnlyRule },
}

local checker = schema.checker

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function sortedJsonFiles(dir: string): { string }
	local out: { string } = {}
	if not runtime.isDir(dir) then
		return out
	end
	for _, name in runtime.listDir(dir) do
		if string.match(name, "%.json$") then
			table.insert(out, `{dir}/{name}`)
		end
	end
	table.sort(out)
	return out
end

local function packDirs(): { string }
	local dirs: { string } = {}
	for _, root in { "packs", "tests/fixtures/scope", "tests/fixtures/invalid" } do
		if runtime.isDir(root) then
			local names = runtime.listDir(root)
			table.sort(names)
			for _, name in names do
				local path = `{root}/{name}`
				if runtime.isDir(path) and runtime.isFile(`{path}/pack.json`) then
					table.insert(dirs, path)
				end
			end
		end
	end
	for _, single in {
		"examples/person",
		"tests/fixtures/valid/full-pack",
		"tests/fixtures/valid/layered-pack",
		"tests/fixtures/sprint/pack",
		"tests/fixtures/scope/packs/sample",
		"tests/fixtures/seats/packs/settings-gate",
	} do
		if runtime.isFile(`{single}/pack.json`) then
			table.insert(dirs, single)
		end
	end
	table.sort(dirs)
	return dirs
end

local function targetFiles(): { string }
	local out: { string } = {}
	for _, dir in { "targets", "tests/fixtures/targets", "tests/fixtures/scope/targets" } do
		for _, file in sortedJsonFiles(dir) do
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

local function packFiles(): { string }
	local out: { string } = {}
	for _, dir in packDirs() do
		table.insert(out, `{dir}/pack.json`)
	end
	return out
end

local function roleFiles(): { string }
	local out: { string } = {}
	for _, dir in packDirs() do
		for _, file in sortedJsonFiles(`{dir}/roles`) do
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

local function launcherFiles(): { string }
	local out: { string } = {}
	for _, dir in packDirs() do
		for _, file in sortedJsonFiles(`{dir}/launchers`) do
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

local function policyFiles(): { string }
	local out: { string } = {}
	for _, dir in packDirs() do
		for _, file in sortedJsonFiles(`{dir}/policies`) do
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

local function workflowFiles(): { string }
	local out: { string } = {}
	for _, dir in { "workflows", "tests/fixtures/workflows" } do
		for _, file in sortedJsonFiles(dir) do
			table.insert(out, file)
		end
	end
	for _, dir in packDirs() do
		for _, file in sortedJsonFiles(`{dir}/workflows`) do
			table.insert(out, file)
		end
	end
	table.sort(out)
	return out
end

local function snapshotFiles(): { string }
	return sortedJsonFiles("tests/fixtures/snapshots")
end

local function runEventFiles(): { string }
	return sortedJsonFiles("tests/fixtures/run-events")
end

local function sessionEventFiles(): { string }
	return sortedJsonFiles("tests/fixtures/session-events")
end

local function activeRunsFiles(): { string }
	return sortedJsonFiles("tests/fixtures/active-runs")
end

local function catalogFiles(): { string }
	return sortedJsonFiles("tests/fixtures/catalog")
end

local function kindFiles(): { string }
	return sortedJsonFiles("tests/fixtures/kinds")
end

local function findingFiles(): { string }
	return sortedJsonFiles("tests/fixtures/findings")
end

local function documentsFiles(): { string }
	return sortedJsonFiles("tests/fixtures/documents")
end

local function changeFactsFiles(): { string }
	return sortedJsonFiles("tests/fixtures/handoffs")
end

local function workspaceFiles(): { string }
	return sortedJsonFiles("tests/fixtures/workspace")
end

local function coordinateFiles(): { string }
	return sortedJsonFiles("tests/fixtures/coordinate")
end

local function runsReportFiles(): { string }
	return sortedJsonFiles("tests/fixtures/runs-report")
end

local function composedRoleCases(): { Case }
	local cases: { Case } = {}
	local names = runtime.listDir("packs")
	table.sort(names)
	for _, name in names do
		local dir = `packs/{name}`
		if runtime.isFile(`{dir}/pack.json`) then
			local loaded = schema.load.pack(dir, { person = false })
			if loaded then
				for _, role in loaded.roles do
					table.insert(cases, { label = `composed:{dir}#{role.id}`, value = role })
				end
			end
		end
	end
	return cases
end

-- Every-field fixtures typed against src/schema/types.luau.
local EVERY_TARGET: schema.Target = {
	id = "example-target",
	path = "../example-target",
	pack = "example-pack@0.1.0",
	setup = {
		{ cwd = ".", run = { "tool", "install" }, paths = { "src/**", "manifest.toml" }, roles = { "engineer" } },
	},
	environment = { "toolchain.toml", ".config/**" },
	checks = {
		{ id = "unit-tests", cwd = "sub", run = { "tool", "test" }, paths = { "sub/**" }, concurrent = true },
	},
	sources = {
		["example-pack"] = "https://example.invalid/example-pack.git",
	},
	seats = {
		["limen/example-pack"] = {
			version = "0.1.0",
			settings = { enabled = true },
			off = { "example-check" },
			notes = "Seat the example pack for agreement coverage.",
		},
	},
	worktrees = "../{id}-runs",
	fetch = "origin",
	env = { EXAMPLE_VAR = "{worktree}/out" },
	bin = { "tools/bin", "/opt/example/bin" },
	models = { ["example-client"] = "example-model" },
	planning = {
		root = ".artifacts",
		briefs = "briefs",
		records = "records",
		notes = "notes",
	},
	integrate = "branch",
	record = "record",
	review = { "Verify the generated check commands before enabling." },
}

local EVERY_PACK: schema.Pack = {
	id = "example-pack",
	version = "0.1.0",
	extends = { "base@0.2.0" },
	roles = { "roles/engineer.json" },
	policies = { commits = "policies/commits.json" },
	templates = { record = "templates/record.md" },
	workflows = { sprint = "workflows/sprint.json" },
	launchers = { client = "launchers/client.json" },
	kinds = { report = "kinds/report.json" },
	guides = {
		{ id = "example-guide", path = "guides/example.md", claim = "Follow the example conventions." },
	},
	checks = {
		{ id = "example-check", claim = "Every example invariant holds", run = { "lune", "run", "{pack}/check.luau", "{snapshot}", "{settings}" } },
	},
	requires = {
		limen = "^0.1.0",
	},
	review = { "Confirm role ownership covers every tracked path." },
	remove = {
		roles = { "engineer" },
	},
}

local EVERY_KIND: schema.Kind = {
	version = "1.0.0",
	extends = "example/base-report@1.0.0",
	description = "Example document kind holding every declared field.",
	key = "number",
	references = {
		parent = { kind = "example/base-report", many = false },
		related = { kind = "example/base-report", many = true },
	},
	status = { "lune", "run", "{pack}/status.luau", "{document}", "{index}" },
	import = { "lune", "run", "{pack}/import.luau", "{source}", "{output}" },
	schema = {
		type = "object",
		required = { "title", "number" },
		additionalProperties = false,
		properties = {
			title = { type = "string", minLength = 1 },
			number = { type = "integer", minimum = 1 },
			parent = { type = "integer", minimum = 1 },
			related = { type = "array", items = { type = "integer", minimum = 1 } },
		},
	},
	sections = {
		{ heading = "Summary", required = true, description = "Brief summary of the document." },
		{ heading = "Notes", required = false },
	},
	template = "templates/report.md",
	guide = "guides/report.md",
}

local EVERY_DOCUMENTS: schema.DocumentsOutput = {
	version = 1,
	target = "example-target",
	documents = {
		{
			path = "reports/r1.md",
			kind = "example/report",
			baseKind = "shared/report",
			version = "1.0.0",
			title = "Report One",
			key = 1,
			fields = {
				kind = "example/report",
				version = "1.0.0",
				number = 1,
				title = "Report One",
			},
			references = {
				parent = "reports/r0.md",
				related = { "reports/r2.md" },
			},
			sections = {
				{ heading = "Summary", line = 8 },
			},
			status = {
				status = "passing",
				detail = "derived from latest run",
			},
			problems = { "reports/r1.md: example problem" },
		},
	},
	problems = { "reports/r1.md: example problem" },
	notices = { 'seat "example" declares kinds but has no seat folder (.limen/seats/example)' },
}

local EVERY_CHANGE_FACTS: schema.ChangeFacts = {
	behavior = "Greets every reader with a single line.",
	interfaces = {
		{
			name = "greet",
			signature = "greet() -> string",
			default = "hello, world",
		},
	},
	constraints = { "Output stays on one line." },
	decisions = {
		{
			decision = "Store the greeting in a plain file",
			reason = "Callers read it directly.",
			anchors = { "src/hello.txt", "src/lib.luau#greet", "docs/**/*.md" },
		},
	},
	open = { "Whether to support alternate languages later." },
}

local EVERY_WORKSPACE: schema.WorkspaceConfig = {
	targets = {
		{ path = "../example-alpha", id = "example-alpha" },
	},
}

local EVERY_COORDINATE: schema.CoordinateReport = {
	version = 1,
	workspace = "/tmp/ws/limen-workspace.json",
	targets = {
		{
			ok = true,
			id = "example-alpha",
			path = "../example-alpha",
			checkout = "/tmp/example-alpha",
			running = {
				{
					id = "20261222T100000Z-aaaa11",
					standing = "client",
					node = "implement",
					brief = "add-feature",
					attempt = 1,
					started = "2026-12-22T10:00:00Z",
				},
			},
			waiting = {
				{
					id = "20261222T110000Z-bbbb22",
					node = "review",
					question = "Accept the change and its docs?",
					resume = "lune run limen run --resume 20261222T110000Z-bbbb22 --answer <answer>",
					options = { "accept", "revise", "stop" },
					brief = "fix-bug",
					started = "2026-12-22T11:00:00Z",
				},
			},
			unlanded = {
				{
					id = "20261222T090000Z-cccc33",
					brief = "clean-up",
					branch = "limen/20261222T090000Z-cccc33",
					base = "main",
					head = "0123456789abcdef0123456789abcdef01234567",
					merge = "git -C /tmp/example-alpha merge --ff-only limen/20261222T090000Z-cccc33",
					note = "Branch left for manual merge.",
				},
			},
			queued = { "next-brief" },
			documents = {
				{
					kind = "example/report",
					total = 2,
					byStatus = {
						done = 1,
						open = 1,
					},
				},
			},
		},
		{
			ok = false,
			id = "example-missing",
			path = "../example-missing",
			error = "target path does not exist",
		},
	},
}

local EVERY_RUNS_REPORT: schema.RunsReport = {
	version = 1,
	filters = {
		target = "example",
		since = "2026-12-01",
	},
	records = 2,
	unreadable = 0,
	rows = {
		{
			role = "engineer",
			launcher = "client-a",
			model = "model-x",
			runs = 2,
			accepted = 1,
			firstAttemptPasses = 1,
			passedCount = 2,
			meanAttemptsToPass = 1.5,
			gateFailures = {
				commands = 1,
			},
			totalCost = 0.25,
			meanCost = 0.125,
			costCount = 2,
			meanTurns = 12,
			turnsCount = 2,
			meanImplementMinutes = 3.5,
			implementMinutesCount = 1,
		},
	},
	missingFields = {
		{
			field = "implement.seconds",
			records = 1,
			rows = 1,
		},
	},
}

local EVERY_ROLE: schema.Role = {
	id = "example-role",
	label = "Example role",
	audience = "People reading the example output",
	owns = { example = { "docs/**", "README.md" } },
	reads = {
		targets = { example = { "docs/**", "README.md", "src/*.txt" } },
		pack = { "roles/example-role.json" },
	},
	forbids = {
		paths = { example = { "internal/**" } },
		vocabulary = { "internal-only" },
	},
	exposes = { example = { "docs/**" } },
}

local EVERY_LAUNCHER: schema.Launcher = {
	id = "example-client",
	description = "Example client launcher holding every declared field.",
	protocol = "acp",
	command = { "client", "-p", "{prompt}", { "--model", "{model}" } },
	hardening = { "--restricted", { "--timeout", "{seconds}s" } },
	unhardened = { "--skip-checks" },
	stdin = "{prompt}",
	allow = { "shell({command})" },
	matches = "regex",
	slashes = "either",
	spend = true,
	reader = { "lune", "run", "{pack}/reader.luau" },
	report = { "lune", "run", "{pack}/report.luau", "{home}" },
	upward = {
		{ name = "INSTRUCTIONS.md", what = "instruction file read from ancestor directories" },
	},
	config = "~/.example-client",
}

local EVERY_POLICY: schema.Policy = {
	id = "example-policy",
	version = "0.1.0",
	source = "Example policy holding every declared field.",
	rules = {
		{
			id = "example-rule",
			check = "forbid",
			off = false,
			says = "Avoid forbidden patterns.",
			patterns = { { pattern = "foo%-bar", detail = "a forbidden phrase" } },
		},
	},
	remove = { "legacy-rule" },
}

local OVERRIDE_BASE: workflow.Workflow = {
	id = "base-workflow",
	version = "0.1.0",
	start = "prep",
	nodes = {
		{ id = "prep", kind = "deterministic", run = "prep", next = "work", onFail = "work" },
		{ id = "work", kind = "agent", run = "work", budget = { usd = 1, turns = 10 }, next = "review", onFail = "review" },
		{
			id = "review",
			kind = "human",
			question = "Approve?",
			options = { "accept", "stop" },
			on = { accept = "finish", stop = "finish" },
			policy = { chained = { when = "always", choose = "accept", ["else"] = "stop" } },
		},
		{ id = "finish", kind = "deterministic", run = "finish" },
	},
}

local function validateWorkflow(value: unknown): (any?, { string })
	if workflowOverride.is(value) then
		local composed, composeIssues = workflowOverride.compose(value :: { [string]: any }, function(name: string): (any, string?)
			if name == "base-workflow" then
				return OVERRIDE_BASE, nil
			end
			local file = `workflows/{name}.json`
			if runtime.isFile(file) then
				return runtime.jsonDecode(runtime.readFile(file)), nil
			end
			return nil, `no workflow called {name}`
		end)
		if composed == nil then
			return nil, composeIssues
		end
		return workflow.validate(composed)
	end
	return workflow.validate(value)
end

local EVERY_WORKFLOW: workflow.Workflow = {
	id = "example-workflow",
	version = "0.1.0",
	description = "Workflow holding every declared field across all four node kinds.",
	inputs = { target = "string", page = "path", tags = "list?", note = "string?" },
	start = "prep",
	finally = "finish",
	limits = { usd = 5, visits = 4 },
	report = "example-report",
	nodes = {
		{
			id = "prep",
			kind = "deterministic",
			run = "prep",
			role = "{brief.role}",
			profile = "read",
			handoff = { to = "work", schema = "change-facts" },
			history = "none",
			next = "work",
			onFail = "work",
		},
		{
			id = "work",
			kind = "agent",
			run = "work",
			role = "{brief.role}",
			profile = "write",
			budget = { usd = 1.5, turns = 20, seconds = 300 },
			retries = 2,
			allowNoChange = true,
			checks = { "gate-check", "script-gate" },
			inputs = { "brief", "diff", "transcripts", "docs/**" },
			receives = { "prep" },
			handoff = { to = "review", schema = "change-facts" },
			history = "none",
			next = "gate-check",
			onFail = "gate-check",
		},
		{
			id = "gate-check",
			kind = "gate",
			run = "gate-check",
			claim = "Every built-in check holds",
			role = "{brief.role}",
			profile = "read",
			handoff = { to = "polish", schema = "change-facts" },
			history = "none",
			next = "script-gate",
			onFail = "script-gate",
		},
		{
			id = "polish",
			kind = "agent",
			run = "polish",
			budget = "{brief.budget}" :: any,
			receives = { "gate-check" },
			next = "review",
			onFail = "review",
		},
		{
			id = "review",
			kind = "human",
			role = "reviewer",
			profile = "read",
			question = "Accept the result?",
			options = { "accept", "stop" },
			on = { accept = "finish", stop = "finish" },
			policy = { chained = { when = "all-gates-passed", choose = "accept", ["else"] = "stop" } },
			receives = { "work" },
			handoff = { to = "finish", schema = "change-facts" },
			history = "none",
		},
		{
			id = "finish",
			kind = "deterministic",
			run = "finish",
			receives = { "review" },
		},
		{
			id = "script-gate",
			kind = "gate",
			run = { "lune", "run", "{limen}/plugs/check.luau", "{snapshot}" },
			claim = "Every scripted check holds",
			next = "polish",
			onFail = "polish",
		},
	},
}

local EVERY_SNAPSHOT: schema.Snapshot = {
	version = 1,
	run = "20261219T141052Z-208dc6",
	node = "comments",
	attempt = 1,
	worktree = "/tmp/example-runs/20261219T141052Z-208dc6",
	base = "0123456789abcdef0123456789abcdef01234567",
	head = "89abcdef0123456789abcdef0123456789abcdef",
	changed = {
		{ code = " M", path = "src/lib.luau" },
		{ code = "??", path = "src/with spaces.luau" },
	},
	paths = {
		"/tmp/example-runs/20261219T141052Z-208dc6/src/lib.luau",
	},
	role = {
		id = "engineer",
		owns = { "src/**" },
		reads = {
			targets = { "src/**", "docs/**" },
			pack = { "roles/engineer.json" },
		},
		forbids = {
			paths = { "secrets/**" },
			vocabulary = { "secret-term" },
		},
		exposes = { "src/api/**" },
	},
	policies = {
		commits = {
			kind = "commits",
			layers = {
				{ pack = "base", source = "the base layer" },
			},
			rules = {
				{ id = "header", check = "header", types = { "feat", "fix" } },
			},
		},
	},
	brief = "/tmp/example/.artifacts/briefs/active/say-hello.md",
	plan = "/tmp/example-runs/20261219T141052Z-208dc6/.limen/local/run/commits.json",
	allowNoChange = true,
	flags = {
		"Each field added to the snapshot.",
	},
	handoff = "/tmp/runs/20261219T141052Z-208dc6/handoffs/condense.json",
	receiver = {
		node = "document",
		role = {
			id = "technical-writer",
			owns = { "docs/**" },
			reads = {
				targets = { "docs/**" },
				pack = { "roles/technical-writer.json" },
			},
			forbids = {
				paths = { "src/**" },
				vocabulary = { "internal" },
			},
			exposes = { "docs/**" },
		},
		inputs = {},
		roles = {
			{
				id = "engineer",
				owns = { "src/**" },
				reads = {
					targets = { "src/**", "docs/**" },
					pack = { "roles/engineer.json" },
				},
				forbids = {
					paths = { "secrets/**" },
					vocabulary = { "secret-term" },
				},
				exposes = { "src/api/**" },
			},
			{
				id = "technical-writer",
				owns = { "docs/**" },
				reads = {
					targets = { "docs/**" },
					pack = { "roles/technical-writer.json" },
				},
				forbids = {
					paths = { "src/**" },
					vocabulary = { "internal" },
				},
				exposes = { "docs/**" },
			},
		},
		target = "example",
	},
	seen = {
		dir = "/tmp/runs/20261219T141052Z-208dc6/inputs/condense-1",
		files = { "brief.md", "diff.patch" },
	},
}

local EVERY_RUN_EVENTS: { Case } = {
	{
		label = "run-event:run.started",
		value = {
			at = "2026-12-21T07:27:00Z",
			run = "20261221T072700Z-7274b7",
			seq = 1,
			kind = "run.started",
			workflow = "sprint",
			version = "0.6.0",
			policy = "interactive",
			target = "example",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:run.resumed",
		value = {
			at = "2026-12-21T07:28:00Z",
			run = "20261221T072700Z-7274b7",
			seq = 2,
			kind = "run.resumed",
			node = "implement",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:node.opened",
		value = {
			at = "2026-12-21T07:28:01Z",
			run = "20261221T072700Z-7274b7",
			seq = 3,
			kind = "node.opened",
			node = "implement",
			nodeKind = "agent",
			role = "engineer",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:attempt.noted",
		value = {
			at = "2026-12-21T07:28:01Z",
			run = "20261221T072700Z-7274b7",
			seq = 4,
			kind = "attempt.noted",
			node = "implement",
			attempt = 2,
			by = "person",
			name = "Operator",
			note = "Pass --non-interactive so the test suite does not wait on stdin.",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:attempt.started",
		value = {
			at = "2026-12-21T07:28:02Z",
			run = "20261221T072700Z-7274b7",
			seq = 4,
			kind = "attempt.started",
			node = "implement",
			attempt = 1,
		} :: schema.RunEvent,
	},
	{
		label = "run-event:session.started",
		value = {
			at = "2026-12-21T07:28:03Z",
			run = "20261221T072700Z-7274b7",
			seq = 5,
			kind = "session.started",
			node = "implement",
			attempt = 1,
			launcher = "scripted",
			model = "example-model",
			transcript = "sessions/implement-1-1.txt",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:session.ended",
		value = {
			at = "2026-12-21T07:28:10Z",
			run = "20261221T072700Z-7274b7",
			seq = 6,
			kind = "session.ended",
			node = "implement",
			attempt = 1,
			launcher = "scripted",
			outcome = "timed-out",
			reason = "timed out after 60 seconds",
			reported = { models = { "example-model" } },
			reportError = "report exited with 2",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:checks.started",
		value = {
			at = "2026-12-21T07:28:10Z",
			run = "20261221T072700Z-7274b7",
			seq = 7,
			kind = "checks.started",
			node = "implement",
			attempt = 1,
		} :: schema.RunEvent,
	},
	{
		label = "run-event:check.passed",
		value = {
			at = "2026-12-21T07:28:11Z",
			run = "20261221T072700Z-7274b7",
			seq = 7,
			kind = "check.passed",
			node = "implement",
			attempt = 1,
			check = "ownership",
			summary = "1 changed file(s), each owned by engineer",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:check.failed",
		value = {
			at = "2026-12-21T07:28:12Z",
			run = "20261221T072700Z-7274b7",
			seq = 8,
			kind = "check.failed",
			node = "implement",
			attempt = 1,
			check = "ownership",
			summary = "1 changed file(s) outside what engineer owns",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:answer.awaited",
		value = {
			at = "2026-12-21T07:28:13Z",
			run = "20261221T072700Z-7274b7",
			seq = 9,
			kind = "answer.awaited",
			node = "review",
			question = "Accept the change?",
			options = { "accept", "revise", "stop" },
		} :: schema.RunEvent,
	},
	{
		label = "run-event:answer.given",
		value = {
			at = "2026-12-21T07:28:14Z",
			run = "20261221T072700Z-7274b7",
			seq = 10,
			kind = "answer.given",
			node = "review",
			option = "revise",
			by = "person",
			name = "Reviewer",
			to = "implement",
			note = "Fix the test.",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:answer.warned",
		value = {
			at = "2026-12-21T07:28:14Z",
			run = "20261221T072700Z-7274b7",
			seq = 11,
			kind = "answer.warned",
			node = "review",
			to = "implement",
			warning = "warning: review note names a command the agent may not run: `make check --strict`; allowed commands: `make check`",
			commands = { "make check --strict" },
			allowed = { "make check" },
		} :: schema.RunEvent,
	},
	{
		label = "run-event:run.pinned",
		value = {
			at = "2026-12-21T07:28:14Z",
			run = "20261221T072700Z-7274b7",
			seq = 11,
			kind = "run.pinned",
			node = "brief",
			pins = {
				brief = "say-hello",
				target = "example",
				attempt = 1,
				ready = true,
			},
		} :: schema.RunEvent,
	},
	{
		label = "run-event:node.closed",
		value = {
			at = "2026-12-21T07:28:15Z",
			run = "20261221T072700Z-7274b7",
			seq = 11,
			kind = "node.closed",
			node = "implement",
			nodeKind = "agent",
			status = "passed",
			summary = "closed by client",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:run.finished",
		value = {
			at = "2026-12-21T07:28:16Z",
			run = "20261221T072700Z-7274b7",
			seq = 12,
			kind = "run.finished",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:run.stopped",
		value = {
			at = "2026-12-21T07:28:17Z",
			run = "20261221T072700Z-7274b7",
			seq = 13,
			kind = "run.stopped",
			node = "implement",
			reason = "stopped by a person",
		} :: schema.RunEvent,
	},
	{
		label = "run-event:client.quota",
		value = {
			at = "2026-12-21T07:28:18Z",
			run = "20261221T072700Z-7274b7",
			seq = 14,
			kind = "client.quota",
			node = "implement",
			attempt = 1,
			launcher = "scripted",
			resets = "2026-12-21T08:28:18Z",
			wait = 3600,
		} :: schema.RunEvent,
	},
}

local EVERY_ACTIVE_RUNS: schema.ActiveRuns = {
	version = 1,
	updated = "2026-12-21T07:28:10Z",
	runs = {
		{
			id = "20261221T072700Z-7274b7",
			workflow = "sprint",
			target = "example",
			brief = "say-hello",
			node = "implement",
			state = "waiting-for-client",
			seq = 7,
			at = "2026-12-21T07:28:10Z",
			dir = "/tmp/runs/20261221T072700Z-7274b7",
			interrupted = true,
		},
		{
			id = "20261221T072800Z-8385c8",
			workflow = "sprint",
			target = "example",
			brief = "say-hello",
			node = "implement",
			state = "working",
			seq = 3,
			at = "2026-12-21T07:28:10Z",
			dir = "/tmp/runs/20261221T072800Z-8385c8",
			runner = { pid = 4242, host = "build-01" },
		},
	},
}

local EVERY_CATALOG: schema.Catalog = {
	version = 1,
	sockets = {
		{ id = "checks", description = "Ordered checks declared by this pack." },
		{ id = "guides", description = "Markdown guides referenced by roles." },
		{ id = "hooks", description = "Custom socket added to the pack schema." },
		{ id = "kinds", description = "Document kind JSON files inside the pack." },
		{ id = "launchers", description = "Launcher JSON files inside the pack." },
		{ id = "policies", description = "Policy JSON files inside the pack." },
		{ id = "roles", description = "Role JSON files inside the pack." },
		{ id = "templates", description = "Template files inside the pack." },
		{ id = "workflows", description = "Workflow override JSON files inside the pack." },
	},
	packs = {
		{
			id = "example-pack",
			version = "0.1.0",
			location = "packs/example-pack",
			origin = "bundled",
			summary = "First sentence from the pack README.",
			extends = { "base@0.2.0" },
			contributions = {
				roles = { { id = "engineer", label = "Engineer" } },
				checks = { { id = "example-check", claim = "Every invariant holds." } },
				guides = { "guides/voice.md" },
				kinds = { "report" },
				launchers = { "example-client" },
				policies = { "commits" },
				templates = { "record" },
				workflows = { "sprint" },
				hooks = { "pre-run" },
			},
			kindBases = {
				report = "shared/report",
			},
		},
	},
	kinds = {
		{
			id = "example-pack/report",
			version = "0.1.0",
			key = { field = "number", inherited = true },
			extends = "shared/report@0.1.0",
			plugs = {
				status = "inherited",
				import = "declared",
			},
			description = "Specialized report kind.",
		},
	},
	matrix = {
		{
			id = "example-pack",
			version = "0.1.0",
			location = "packs/example-pack",
			sockets = {
				checks = true,
				guides = true,
				hooks = true,
				kinds = true,
				launchers = true,
				policies = true,
				roles = true,
				templates = true,
				workflows = true,
			},
		},
	},
	target = {
		id = "example-target",
		file = "targets/example-target.json",
		pack = "example-pack@0.1.0",
		layers = {
			{ id = "base", version = "0.2.0", location = "packs/base", person = false },
			{ id = "person", version = "0.1.0", location = "examples/person", person = true },
			{ id = "example-pack", version = "0.1.0", location = "packs/example-pack", person = false },
		},
		seats = {
			{ key = "limen/example-seat", version = "0.1.0", settings = { "mode", "strict" } },
		},
	},
}

local EVERY_FINDING: schema.FindingsDocument = {
	version = 1,
	check = "example-ns/example-pack/example-check",
	findings = {
		{
			path = "src/example.luau",
			line = 4,
			rule = "example-rule",
			message = "Added line breaks example-rule.",
			severity = "error",
			added = true,
		},
		{
			path = "docs/guide.md",
			rule = "existing-rule",
			message = "Existing text has a notice.",
			severity = "info",
			added = false,
		},
	},
}

local function findingEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-findings-array",
			value = { version = 1, check = "pack-a/check-a", findings = {} },
		},
		{
			label = "edge:warning-severity",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						line = 1,
						rule = "warn-rule",
						message = "Check this line.",
						severity = "warning",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:version-two-refused",
			value = { version = 2, check = "pack-a/check-a", findings = {} },
		},
		{
			label = "edge:library-check-id-allowed",
			value = { version = 1, check = "@lib/pack-a/check-a", findings = {} },
		},
		{
			label = "edge:library-limen-check-id-refused",
			value = { version = 1, check = "@limen/pack-a/check-a", findings = {} },
		},
		{
			label = "edge:library-check-id-missing-check-refused",
			value = { version = 1, check = "@lib/pack-a", findings = {} },
		},
		{
			label = "edge:unqualified-check-id-refused",
			value = { version = 1, check = "check-only", findings = {} },
		},
		{
			label = "edge:check-id-double-slash-refused",
			value = { version = 1, check = "pack-a//check-a", findings = {} },
		},
		{
			label = "edge:check-id-uppercase-refused",
			value = { version = 1, check = "Pack/check", findings = {} },
		},
		{
			label = "edge:line-zero-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						line = 0,
						rule = "r",
						message = "bad line",
						severity = "error",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:line-float-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						line = 2.5,
						rule = "r",
						message = "bad line",
						severity = "error",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:invalid-severity-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						rule = "r",
						message = "bad severity",
						severity = "critical",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:invalid-rule-id-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						rule = "Bad_Rule",
						message = "bad rule",
						severity = "error",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:empty-path-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "",
						rule = "r",
						message = "bad path",
						severity = "error",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:empty-message-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						rule = "r",
						message = "",
						severity = "error",
						added = true,
					},
				},
			},
		},
		{
			label = "edge:non-boolean-added-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						rule = "r",
						message = "bad added",
						severity = "error",
						added = "yes",
					},
				},
			},
		},
		{
			label = "edge:extra-finding-property-refused",
			value = {
				version = 1,
				check = "pack-a/check-a",
				findings = {
					{
						path = "src/a.luau",
						rule = "r",
						message = "extra",
						severity = "info",
						added = false,
						extra = true,
					},
				},
			},
		},
	}
end

local function runEventEdgeCases(): { Case }
	return {
		{
			label = "edge:bad-timestamp",
			value = { at = "not-a-time", run = "r1", seq = 1, kind = "run.finished" },
		},
		{
			label = "edge:fractional-timestamp",
			value = { at = "2026-12-21T07:27:00.123Z", run = "r1", seq = 1, kind = "run.finished" },
		},
		{
			label = "edge:seq-zero",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 0, kind = "run.finished" },
		},
		{
			label = "edge:seq-float",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1.5, kind = "run.finished" },
		},
		{
			label = "edge:unknown-kind",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "run.unknown" },
		},
		{
			label = "edge:bad-session-outcome",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.ended", node = "work", attempt = 1, outcome = "crashed" },
		},
		{
			label = "edge:empty-options",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "answer.awaited", node = "review", question = "Ok?", options = {} },
		},
		{
			label = "edge:empty-summary-allowed",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "node.closed", node = "prep", nodeKind = "deterministic", status = "passed", summary = "" },
		},
		{
			label = "edge:bad-transcript-absolute",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.started", node = "implement", attempt = 1, launcher = "scripted", transcript = "/abs/sessions/implement-1-1.txt" },
		},
		{
			label = "edge:bad-transcript-traversal",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.started", node = "implement", attempt = 1, launcher = "scripted", transcript = "../sessions/implement-1-1.txt" },
		},
		{
			label = "edge:session-started-empty-model",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.started", node = "implement", attempt = 1, launcher = "scripted", model = "" },
		},
		{
			label = "edge:session-ended-empty-reported-object",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.ended", node = "implement", attempt = 1, outcome = "finished", reported = {} },
		},
		{
			label = "edge:session-ended-empty-reported-models",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.ended", node = "implement", attempt = 1, outcome = "finished", reported = { models = {} } },
		},
		{
			label = "edge:session-ended-empty-model-name",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.ended", node = "implement", attempt = 1, outcome = "finished", reported = { models = { "" } } },
		},
		{
			label = "edge:session-ended-empty-report-error",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "session.ended", node = "implement", attempt = 1, outcome = "finished", reportError = "" },
		},
		{
			label = "edge:checks-started-attempt-zero",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "checks.started", node = "implement", attempt = 0 },
		},
		{
			label = "edge:attempt-noted-attempt-zero",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "attempt.noted", node = "implement", attempt = 0, by = "person", name = "Operator", note = "retry" },
		},
		{
			label = "edge:attempt-noted-by-policy",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "attempt.noted", node = "implement", attempt = 2, by = "policy", name = "Operator", note = "retry" },
		},
		{
			label = "edge:attempt-noted-empty-note",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "attempt.noted", node = "implement", attempt = 2, by = "person", name = "Operator", note = "" },
		},
		{
			label = "edge:run-pinned-empty-pins",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "run.pinned", node = "brief", pins = {} },
		},
		{
			label = "edge:run-pinned-nested-value",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "run.pinned", node = "setup", pins = { setup = { outputs = {} } } },
		},
		{
			label = "edge:run-pinned-empty-key",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "run.pinned", node = "brief", pins = { [""] = "x" } },
		},
		{
			label = "edge:run-pinned-scalars",
			value = { at = "2026-12-21T07:27:00Z", run = "r1", seq = 1, kind = "run.pinned", node = "brief", pins = { a = "", b = 0, c = false } },
		},
		{
			label = "edge:answer-warned-empty-commands",
			value = {
				at = "2026-12-21T07:27:00Z",
				run = "r1",
				seq = 1,
				kind = "answer.warned",
				node = "review",
				warning = "warning: disallowed command",
				commands = {},
				allowed = { "make check" },
			},
		},
		{
			label = "edge:answer-warned-empty-allowed",
			value = {
				at = "2026-12-21T07:27:00Z",
				run = "r1",
				seq = 1,
				kind = "answer.warned",
				node = "review",
				warning = "warning: disallowed command",
				commands = { "make check --strict" },
				allowed = {},
			},
		},
		{
			label = "edge:answer-warned-empty-warning",
			value = {
				at = "2026-12-21T07:27:00Z",
				run = "r1",
				seq = 1,
				kind = "answer.warned",
				node = "review",
				warning = "",
				commands = { "make check --strict" },
				allowed = { "make check" },
			},
		},
	}
end

local function activeRunsEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-runs-allowed",
			value = { version = 1, updated = "2026-12-21T07:27:00Z", runs = {} },
		},
		{
			label = "edge:version-2-refused",
			value = { version = 2, updated = "2026-12-21T07:27:00Z", runs = {} },
		},
		{
			label = "edge:bad-state-refused",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{ id = "r1", workflow = "sprint", state = "finished", seq = 1, at = "2026-12-21T07:27:00Z", dir = "/runs/r1" },
				},
			},
		},
		{
			label = "edge:minimal-active-run",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{ id = "r1", workflow = "sprint", state = "working", seq = 1, at = "2026-12-21T07:27:00Z", dir = "/runs/r1" },
				},
			},
		},
		{
			label = "edge:working-with-runner-allowed",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{
						id = "r1",
						workflow = "sprint",
						state = "working",
						seq = 1,
						at = "2026-12-21T07:27:00Z",
						dir = "/runs/r1",
						runner = { pid = 123, host = "build-01" },
					},
				},
			},
		},
		{
			label = "edge:runner-without-host-refused",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{
						id = "r1",
						workflow = "sprint",
						state = "working",
						seq = 1,
						at = "2026-12-21T07:27:00Z",
						dir = "/runs/r1",
						runner = { pid = 123 },
					},
				},
			},
		},
		{
			label = "edge:runner-pid-not-integer-refused",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{
						id = "r1",
						workflow = "sprint",
						state = "working",
						seq = 1,
						at = "2026-12-21T07:27:00Z",
						dir = "/runs/r1",
						runner = { pid = "123", host = "build-01" },
					},
				},
			},
		},
		{
			label = "edge:interrupted-wrong-type-refused",
			value = {
				version = 1,
				updated = "2026-12-21T07:27:00Z",
				runs = {
					{
						id = "r1",
						workflow = "sprint",
						state = "waiting-for-client",
						seq = 1,
						at = "2026-12-21T07:27:00Z",
						dir = "/runs/r1",
						interrupted = "true",
					},
				},
			},
		},
	}
end

local function catalogEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-catalog-allowed",
			value = { version = 1, sockets = {}, packs = {}, kinds = {}, matrix = {} },
		},
		{
			label = "edge:version-2-refused",
			value = { version = 2, sockets = {}, packs = {}, kinds = {}, matrix = {} },
		},
		{
			label = "edge:empty-socket-description-allowed",
			value = {
				version = 1,
				sockets = { { id = "custom", description = "" } },
				packs = {},
				kinds = {},
				matrix = {},
			},
		},
		{
			label = "edge:bad-origin-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {
					{
						id = "demo",
						version = "0.1.0",
						location = "packs/demo",
						origin = "remote",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
					},
				},
				kinds = {},
				matrix = {},
			},
		},
		{
			label = "edge:bad-extra-contribution-type-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {
					{
						id = "demo",
						version = "0.1.0",
						location = "packs/demo",
						origin = "packs",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
							hooks = "not-a-list",
						},
					},
				},
				kinds = {},
				matrix = {},
			},
		},
		{
			label = "edge:non-boolean-matrix-cell-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {},
				matrix = {
					{
						id = "demo",
						version = "0.1.0",
						location = "packs/demo",
						sockets = { roles = "yes" },
					},
				},
			},
		},
		{
			label = "edge:empty-summary-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {
					{
						id = "demo",
						version = "0.1.0",
						location = "packs/demo",
						origin = "packs",
						summary = "",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
					},
				},
				kinds = {},
				matrix = {},
			},
		},
		{
			label = "edge:duplicate-pack-ids-allowed",
			value = {
				version = 1,
				sockets = { { id = "roles", description = "Role files." } },
				packs = {
					{
						id = "shared",
						version = "0.1.0",
						location = "/repos/shared",
						origin = "packs",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
					},
					{
						id = "shared",
						version = "0.2.0",
						location = "/proj/.limen/packs/shared",
						origin = "target-installed",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
					},
				},
				kinds = {},
				matrix = {
					{ id = "shared", version = "0.1.0", location = "/repos/shared", sockets = { roles = false } },
					{ id = "shared", version = "0.2.0", location = "/proj/.limen/packs/shared", sockets = { roles = false } },
				},
			},
		},
		{
			label = "edge:minimal-kind-entry-allowed",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", plugs = {} },
				},
				matrix = {},
			},
		},
		{
			label = "edge:unqualified-kind-id-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "note", version = "0.1.0", plugs = {} },
				},
				matrix = {},
			},
		},
		{
			label = "edge:bad-kind-plug-origin-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", plugs = { status = "own" } },
				},
				matrix = {},
			},
		},
		{
			label = "edge:unknown-kind-plug-key-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", plugs = { check = "declared" } },
				},
				matrix = {},
			},
		},
		{
			label = "edge:bad-kind-extends-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", extends = "base/note", plugs = {} },
				},
				matrix = {},
			},
		},
		{
			label = "edge:empty-kind-key-field-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", key = { field = "", inherited = false }, plugs = {} },
				},
				matrix = {},
			},
		},
		{
			label = "edge:library-pack-and-kind-allowed",
			value = {
				version = 1,
				sockets = {},
				packs = {
					{
						id = "@lib/a",
						version = "1.0.0",
						location = ".limen/local/packs/@lib/a",
						origin = "target-installed",
						extends = { "@lib/base@1.0.0" },
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = { "note" },
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
						kindBases = { note = "@other/base/note" },
					},
				},
				kinds = {
					{
						id = "@lib/a/note",
						version = "1.0.0",
						extends = "@other/base/note@1.0.0",
						plugs = {},
					},
				},
				matrix = {
					{ id = "@lib/a", version = "1.0.0", location = ".limen/local/packs/@lib/a", sockets = {} },
				},
			},
		},
		{
			label = "edge:library-limen-pack-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {
					{
						id = "@limen/a",
						version = "1.0.0",
						location = ".limen/local/packs/@limen/a",
						origin = "target-installed",
						extends = {},
						contributions = {
							roles = {},
							checks = {},
							guides = {},
							kinds = {},
							launchers = {},
							policies = {},
							templates = {},
							workflows = {},
						},
					},
				},
				kinds = {},
				matrix = {},
			},
		},
		{
			label = "edge:empty-kind-description-refused",
			value = {
				version = 1,
				sockets = {},
				packs = {},
				kinds = {
					{ id = "demo/note", version = "0.1.0", plugs = {}, description = "" },
				},
				matrix = {},
			},
		},
	}
end

local EVERY_WORKFLOW_OVERRIDE: { [string]: any } = {
	extends = "base-workflow",
	id = "custom-workflow",
	version = "0.2.0",
	description = "Override holding every declared field and adding all node kinds.",
	inputs = { target = "string", note = "string?" },
	start = "extra-det",
	finally = "finish",
	limits = { usd = 8, visits = 3 },
	report = "custom-report",
	remove = {},
	patch = {
		prep = {
			id = "prep",
			kind = "deterministic",
			run = "prep",
			role = "{brief.role}",
			profile = "read",
			history = "none",
			next = "work",
			onFail = "work",
		},
		work = {
			retries = 1,
			allowNoChange = true,
			checks = { "prep" },
			budget = { usd = 2, turns = 15, seconds = 120 },
			inputs = { "brief", "docs/**" },
		},
		review = {
			question = "Ship?",
			options = { "accept", "stop" },
			on = { accept = "finish", stop = "finish" },
			policy = { chained = { when = "all-gates-passed", choose = "accept", ["else"] = "stop" } },
		},
	},
	add = {
		{
			id = "extra-det",
			kind = "deterministic",
			run = "extra-det",
			handoff = { to = "extra-agent", schema = "change-facts" },
			next = "extra-gate",
			onFail = "extra-gate",
		},
		{
			id = "extra-gate",
			kind = "gate",
			run = { "lune", "run", "{limen}/plugs/check.luau", "{snapshot}" },
			claim = "Every extra check holds",
			handoff = { to = "extra-agent", schema = "change-facts" },
			next = "extra-agent",
			onFail = "extra-agent",
		},
		{
			id = "extra-agent",
			kind = "agent",
			run = "extra-agent",
			budget = { usd = 0.5, turns = 5 },
			receives = { "extra-det", "extra-gate" },
			handoff = { to = "extra-human", schema = "change-facts" },
			next = "extra-human",
			onFail = "extra-human",
		},
		{
			id = "extra-human",
			kind = "human",
			question = "Continue?",
			options = { "yes", "no" },
			on = { yes = "extra-end", no = "extra-end" },
			policy = { chained = { when = "always", choose = "yes", ["else"] = "no" } },
			receives = { "extra-agent" },
			handoff = { to = "extra-end", schema = "change-facts" },
		},
		{
			id = "extra-end",
			kind = "deterministic",
			run = "extra-end",
			receives = { "extra-human" },
			next = "prep",
			onFail = "prep",
		},
	},
}

local function baseRole(patch: { [string]: unknown }?): { [string]: unknown }
	local role: { [string]: unknown } = {
		id = "writer",
		label = "Writer",
		audience = "Readers",
		owns = {},
		reads = { targets = {}, pack = {} },
		forbids = { paths = {}, vocabulary = {} },
		exposes = {},
	}
	if patch then
		for k, v in patch do
			role[k] = v
		end
	end
	return role
end

local function targetEdgeCases(): { Case }
	return {
		{
			label = "edge:oracles-refused",
			value = {
				id = "bad",
				path = "../bad",
				pack = "base@0.1.0",
				oracles = {
					gates = { { id = "check", cwd = ".", run = { "echo" } } },
				},
			},
		},
		{
			label = "edge:empty-setup-allowed",
			value = { id = "ok", path = ".", pack = "base@0.1.0", setup = {}, env = {}, planning = {} },
		},
		{
			label = "edge:fetch-leading-underscore",
			value = { id = "bad", path = ".", pack = "base@0.1.0", fetch = "_origin" },
		},
		{
			label = "edge:env-invalid-name",
			value = { id = "bad", path = ".", pack = "base@0.1.0", env = { ["1BAD"] = "x" } },
		},
		{
			label = "edge:env-empty-value",
			value = { id = "bad", path = ".", pack = "base@0.1.0", env = { OK = "" } },
		},
		{
			label = "edge:planning-dot",
			value = { id = "bad", path = ".", pack = "base@0.1.0", planning = { root = "." } },
		},
		{
			label = "edge:setup-cwd-dotdot",
			value = { id = "bad", path = ".", pack = "base@0.1.0", setup = { { cwd = "..", run = { "echo" } } } },
		},
		{
			label = "edge:setup-empty-run",
			value = { id = "bad", path = ".", pack = "base@0.1.0", setup = { { cwd = ".", run = {} } } },
		},
		{
			label = "edge:worktrees-backslash",
			value = { id = "bad", path = ".", pack = "base@0.1.0", worktrees = "..\\runs" },
		},
		{
			label = "edge:integrate-unknown",
			value = { id = "bad", path = ".", pack = "base@0.1.0", integrate = "rebase" },
		},
		{
			label = "edge:empty-checks",
			value = { id = "bad", path = ".", pack = "base@0.1.0", checks = {} },
		},
		{
			label = "edge:empty-environment",
			value = { id = "bad", path = ".", pack = "base@0.1.0", environment = {} },
		},
		{
			label = "edge:no-path-allowed",
			value = { id = "ok", pack = "base@0.1.0" },
		},
		{
			label = "edge:local-pack-path",
			value = { id = "ok", pack = "./packs/sample" },
		},
		{
			label = "edge:local-pack-dot-only",
			value = { id = "bad", pack = "./" },
		},
		{
			label = "edge:local-pack-dotdot",
			value = { id = "bad", pack = "./../outside" },
		},
		{
			label = "edge:local-pack-backslash",
			value = { id = "bad", pack = "./packs\\sample" },
		},
		{
			label = "edge:local-pack-drive",
			value = { id = "bad", pack = "./C:foo" },
		},
		{
			label = "edge:local-pack-trailing-slash",
			value = { id = "bad", pack = "./packs/sample/" },
		},
		{
			label = "edge:local-pack-no-prefix",
			value = { id = "bad", pack = "packs/sample" },
		},
		{
			label = "edge:empty-seats-allowed",
			value = { id = "ok", pack = "base@0.1.0", seats = {} },
		},
		{
			label = "edge:seat-empty-settings-allowed",
			value = { id = "ok", pack = "base@0.1.0", seats = { ["limen/layers"] = { version = "0.1.0", settings = {} } } },
		},
		{
			label = "edge:seat-bad-namespace",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["other/layers"] = { version = "0.1.0", settings = {} } } },
		},
		{
			label = "edge:seat-bad-pack-id",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/Bad_Name"] = { version = "0.1.0", settings = {} } } },
		},
		{
			label = "edge:seat-sourced-id-allowed",
			value = { id = "ok", pack = "base@0.1.0", seats = { layers = { version = "0.1.0", settings = {} } } },
		},
		{
			label = "edge:seat-bad-bare-id",
			value = { id = "bad", pack = "base@0.1.0", seats = { Bad_Name = { version = "0.1.0", settings = {} } } },
		},
		{
			label = "edge:sources-empty-allowed",
			value = { id = "ok", pack = "base@0.1.0", sources = {} },
		},
		{
			label = "edge:sources-url-and-paths",
			value = {
				id = "ok",
				pack = "base@0.1.0",
				sources = {
					["shared-pack"] = "https://example.invalid/shared-pack.git",
					["local-pack"] = "../shared-pack",
					["win-pack"] = "C:\\packs\\win-pack",
				},
			},
		},
		{
			label = "edge:sources-bad-pack-id",
			value = { id = "bad", pack = "base@0.1.0", sources = { Bad_Id = "../pack" } },
		},
		{
			label = "edge:sources-empty-value",
			value = { id = "bad", pack = "base@0.1.0", sources = { shared = "" } },
		},
		{
			label = "edge:sources-whitespace-only",
			value = { id = "bad", pack = "base@0.1.0", sources = { shared = "   " } },
		},
		{
			label = "edge:sources-leading-space",
			value = { id = "bad", pack = "base@0.1.0", sources = { shared = " ../pack" } },
		},
		{
			label = "edge:sources-newline",
			value = { id = "bad", pack = "base@0.1.0", sources = { shared = "../pack\nextra" } },
		},
		{
			label = "edge:seat-bad-version",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/layers"] = { version = "1.0", settings = {} } } },
		},
		{
			label = "edge:seat-array-settings",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/layers"] = { version = "0.1.0", settings = { "a" } } } },
		},
		{
			label = "edge:seat-empty-notes",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/layers"] = { version = "0.1.0", settings = {}, notes = "" } } },
		},
		{
			label = "edge:seat-off-valid",
			value = { id = "ok", pack = "base@0.1.0", seats = { ["limen/style"] = { version = "0.1.0", settings = {}, off = { "tone", "clarity" } } } },
		},
		{
			label = "edge:seat-off-empty",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/style"] = { version = "0.1.0", settings = {}, off = {} } } },
		},
		{
			label = "edge:seat-off-not-array",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/style"] = { version = "0.1.0", settings = {}, off = "tone" } } },
		},
		{
			label = "edge:seat-off-bad-id",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["limen/style"] = { version = "0.1.0", settings = {}, off = { "Bad_Id" } } } },
		},
		{
			label = "edge:bin-relative-and-absolute",
			value = { id = "ok", pack = "base@0.1.0", bin = { "tools/bin", "../shared/bin", ".", "/opt/tools/bin", "C:/Tools/bin" } },
		},
		{
			label = "edge:bin-empty-list",
			value = { id = "bad", pack = "base@0.1.0", bin = {} },
		},
		{
			label = "edge:bin-not-array",
			value = { id = "bad", pack = "base@0.1.0", bin = "tools/bin" },
		},
		{
			label = "edge:bin-empty-entry",
			value = { id = "bad", pack = "base@0.1.0", bin = { "" } },
		},
		{
			label = "edge:bin-non-string",
			value = { id = "bad", pack = "base@0.1.0", bin = { 42 } },
		},
		{
			label = "edge:bin-backslash",
			value = { id = "bad", pack = "base@0.1.0", bin = { "tools\\bin" } },
		},
		{
			label = "edge:bin-drive-relative",
			value = { id = "bad", pack = "base@0.1.0", bin = { "C:tools/bin" } },
		},
		{
			label = "edge:bin-drive-bare",
			value = { id = "bad", pack = "base@0.1.0", bin = { "C:" } },
		},
		{
			label = "edge:models-empty-allowed",
			value = { id = "ok", pack = "base@0.1.0", models = {} },
		},
		{
			label = "edge:models-bad-launcher-id",
			value = { id = "bad", pack = "base@0.1.0", models = { Bad_Launcher = "m1" } },
		},
		{
			label = "edge:models-empty-model",
			value = { id = "bad", pack = "base@0.1.0", models = { scripted = "" } },
		},
		{
			label = "edge:check-concurrent-true",
			value = { id = "ok", pack = "base@0.1.0", checks = { { id = "tests", cwd = ".", run = { "echo" }, concurrent = true } } },
		},
		{
			label = "edge:check-concurrent-false",
			value = { id = "ok", pack = "base@0.1.0", checks = { { id = "tests", cwd = ".", run = { "echo" }, concurrent = false } } },
		},
		{
			label = "edge:check-concurrent-non-boolean",
			value = { id = "bad", pack = "base@0.1.0", checks = { { id = "tests", cwd = ".", run = { "echo" }, concurrent = "yes" } } },
		},
		{
			label = "edge:sources-library-key-allowed",
			value = {
				id = "ok",
				pack = "@lib/a@1.0.0",
				sources = { ["@lib"] = "../lib-repo" },
				seats = { ["@lib/a"] = { version = "1.0.0", settings = {} } },
			},
		},
		{
			label = "edge:sources-reserved-limen-library-refused",
			value = { id = "bad", pack = "base@0.1.0", sources = { ["@limen"] = "../lib-repo" } },
		},
		{
			label = "edge:sources-library-with-slash-refused",
			value = { id = "bad", pack = "base@0.1.0", sources = { ["@lib/a"] = "../lib-repo" } },
		},
		{
			label = "edge:pack-reserved-limen-library-refused",
			value = { id = "bad", pack = "@limen/a@1.0.0" },
		},
		{
			label = "edge:seat-reserved-limen-library-refused",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["@limen/a"] = { version = "1.0.0", settings = {} } } },
		},
		{
			label = "edge:seat-library-missing-pack-refused",
			value = { id = "bad", pack = "base@0.1.0", seats = { ["@lib"] = { version = "1.0.0", settings = {} } } },
		},
		{
			label = "edge:setup-concurrent-refused",
			value = { id = "bad", pack = "base@0.1.0", setup = { { cwd = ".", run = { "echo" }, concurrent = true } } },
		},
		{
			label = "edge:setup-roles-valid",
			value = { id = "ok", pack = "base@0.1.0", setup = { { cwd = ".", run = { "echo" }, roles = { "engineer" }, paths = { "src/**" } } } },
		},
		{
			label = "edge:setup-roles-empty-refused",
			value = { id = "bad", pack = "base@0.1.0", setup = { { cwd = ".", run = { "echo" }, roles = {} } } },
		},
		{
			label = "edge:setup-roles-bad-id-refused",
			value = { id = "bad", pack = "base@0.1.0", setup = { { cwd = ".", run = { "echo" }, roles = { "Bad_Role" } } } },
		},
	}
end

local function packEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-optional-maps-and-lists",
			value = {
				id = "minimal",
				version = "0.1.0",
				extends = {},
				roles = {},
				policies = {},
				templates = {},
				workflows = {},
				launchers = {},
				kinds = {},
				remove = {},
			},
		},
		{
			label = "edge:empty-review",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, review = {} },
		},
		{
			label = "edge:empty-remove-roles",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, remove = { roles = {} } },
		},
		{
			label = "edge:role-not-json",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = { "roles/writer.txt" } },
		},
		{
			label = "edge:role-wildcard",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = { "roles/*.json" } },
		},
		{
			label = "edge:template-wildcard",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, templates = { record = "templates/*.md" } },
		},
		{
			label = "edge:policy-bad-key",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, policies = { Bad_Key = "policies/commits.json" } },
		},
		{
			label = "edge:empty-checks",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, checks = {} },
		},
		{
			label = "edge:guides-valid-markdown-variants",
			value = {
				id = "ok",
				version = "0.1.0",
				extends = {},
				roles = {},
				guides = {
					{ id = "tone", path = "guides/tone.md", claim = "Keep writing plain." },
					{ id = "clarity", path = "guides/CLARITY.MD", claim = "State one point per sentence." },
					{ id = "layout", path = "guides/layout.Markdown", claim = "Use short sections." },
				},
			},
		},
		{
			label = "edge:empty-guides",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = {} },
		},
		{
			label = "edge:guide-not-markdown",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "guides/tone.txt", claim = "Keep writing plain." } } },
		},
		{
			label = "edge:guide-wildcard-path",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "guides/*.md", claim = "Keep writing plain." } } },
		},
		{
			label = "edge:guide-escape-path",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "../tone.md", claim = "Keep writing plain." } } },
		},
		{
			label = "edge:guide-multiline-claim",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "guides/tone.md", claim = "First line\nSecond line" } } },
		},
		{
			label = "edge:guide-empty-claim",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "guides/tone.md", claim = "" } } },
		},
		{
			label = "edge:guide-bad-id",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "Bad_Id", path = "guides/tone.md", claim = "Keep writing plain." } } },
		},
		{
			label = "edge:guide-extra-field",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, guides = { { id = "tone", path = "guides/tone.md", claim = "Keep writing plain.", extra = true } } },
		},
		{
			label = "edge:check-empty-run",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, checks = { { id = "lint", claim = "Lint passes", run = {} } } },
		},
		{
			label = "edge:check-missing-claim",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, checks = { { id = "lint", run = { "echo" } } } },
		},
		{
			label = "edge:check-bad-id",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, checks = { { id = "Bad_Id", claim = "Lint passes", run = { "echo" } } } },
		},
		{
			label = "edge:requires-empty-allowed",
			value = { id = "ok", version = "0.1.0", extends = {}, roles = {}, requires = {} },
		},
		{
			label = "edge:requires-valid-ranges",
			value = { id = "ok", version = "0.1.0", extends = {}, roles = {}, requires = { limen = ">=0.1.0 <0.2.0 || ^1.0.0" } },
		},
		{
			label = "edge:requires-bad-range",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, requires = { limen = "^0.1" } },
		},
		{
			label = "edge:requires-empty-range",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, requires = { limen = "" } },
		},
		{
			label = "edge:requires-trailing-space",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, requires = { limen = "^0.1.0 " } },
		},
		{
			label = "edge:requires-unknown-host",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, requires = { other = "^0.1.0" } },
		},
		{
			label = "edge:kind-bad-key",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, kinds = { Bad_Kind = "kinds/report.json" } },
		},
		{
			label = "edge:library-pack-id-and-extends-allowed",
			value = { id = "@lib/a", version = "1.0.0", extends = { "@lib/base@1.0.0" }, roles = {} },
		},
		{
			label = "edge:library-limen-pack-id-refused",
			value = { id = "@limen/a", version = "1.0.0", extends = {}, roles = {} },
		},
		{
			label = "edge:library-limen-pack-extends-refused",
			value = { id = "ok", version = "1.0.0", extends = { "@limen/a@1.0.0" }, roles = {} },
		},
		{
			label = "edge:library-pack-id-missing-pack-refused",
			value = { id = "@lib", version = "1.0.0", extends = {}, roles = {} },
		},
		{
			label = "edge:kind-not-json",
			value = { id = "bad", version = "0.1.0", extends = {}, roles = {}, kinds = { report = "kinds/report.md" } },
		},
	}
end

local function kindEdgeCases(): { Case }
	return {
		{
			label = "edge:minimal-kind",
			value = { version = "0.1.0", schema = {}, sections = {} },
		},
		{
			label = "edge:bad-version",
			value = { version = "1.0", schema = {}, sections = {} },
		},
		{
			label = "edge:bad-extends-unqualified",
			value = { version = "0.1.0", extends = "report@1.0.0", schema = {}, sections = {} },
		},
		{
			label = "edge:bad-extends-no-version",
			value = { version = "0.1.0", extends = "example/report", schema = {}, sections = {} },
		},
		{
			label = "edge:schema-not-object",
			value = { version = "0.1.0", schema = { "a" }, sections = {} },
		},
		{
			label = "edge:section-empty-heading",
			value = { version = "0.1.0", schema = {}, sections = { { heading = "", required = true } } },
		},
		{
			label = "edge:section-non-boolean-required",
			value = { version = "0.1.0", schema = {}, sections = { { heading = "Summary", required = "yes" } } },
		},
		{
			label = "edge:template-wildcard",
			value = { version = "0.1.0", schema = {}, sections = {}, template = "templates/*.md" },
		},
		{
			label = "edge:guide-escapes-root",
			value = { version = "0.1.0", schema = {}, sections = {}, guide = "../outside.md" },
		},
		{
			label = "edge:empty-key-refused",
			value = { version = "0.1.0", key = "", schema = {}, sections = {} },
		},
		{
			label = "edge:empty-references-allowed",
			value = { version = "0.1.0", references = {}, schema = {}, sections = {} },
		},
		{
			label = "edge:reference-unqualified-kind-refused",
			value = { version = "0.1.0", references = { report = { kind = "report" } }, schema = {}, sections = {} },
		},
		{
			label = "edge:reference-non-boolean-many-refused",
			value = { version = "0.1.0", references = { report = { kind = "example/report", many = "yes" } }, schema = {}, sections = {} },
		},
		{
			label = "edge:reference-default-many-allowed",
			value = { version = "0.1.0", references = { report = { kind = "example/report" } }, schema = {}, sections = {} },
		},
		{
			label = "edge:status-empty-command-refused",
			value = { version = "0.1.0", status = {}, schema = {}, sections = {} },
		},
		{
			label = "edge:status-empty-arg-refused",
			value = { version = "0.1.0", status = { "lune", "" }, schema = {}, sections = {} },
		},
		{
			label = "edge:import-empty-command-refused",
			value = { version = "0.1.0", import = {}, schema = {}, sections = {} },
		},
		{
			label = "edge:library-kind-extends-and-ref-allowed",
			value = {
				version = "0.1.0",
				extends = "@lib/a/note@1.0.0",
				references = { parent = { kind = "@lib/a/note" } },
				schema = {},
				sections = {},
			},
		},
		{
			label = "edge:library-limen-kind-extends-refused",
			value = { version = "0.1.0", extends = "@limen/a/note@1.0.0", schema = {}, sections = {} },
		},
		{
			label = "edge:library-limen-kind-ref-refused",
			value = { version = "0.1.0", references = { parent = { kind = "@limen/a/note" } }, schema = {}, sections = {} },
		},
		{
			label = "edge:library-kind-ref-missing-kind-refused",
			value = { version = "0.1.0", references = { parent = { kind = "@lib/a" } }, schema = {}, sections = {} },
		},
		{
			label = "edge:import-empty-arg-refused",
			value = { version = "0.1.0", import = { "lune", "" }, schema = {}, sections = {} },
		},
	}
end

local function documentsEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-documents-allowed",
			value = { version = 1, target = "sample", documents = {} },
		},
		{
			label = "edge:version-2-refused",
			value = { version = 2, target = "sample", documents = {} },
		},
		{
			label = "edge:bad-target-id-refused",
			value = { version = 1, target = "Bad_Target", documents = {} },
		},
		{
			label = "edge:minimal-document-allowed",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = {}, sections = {} },
				},
			},
		},
		{
			label = "edge:string-key-allowed",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", key = "doc-1", fields = {}, references = {}, sections = {} },
				},
			},
		},
		{
			label = "edge:empty-string-key-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", key = "", fields = {}, references = {}, sections = {} },
				},
			},
		},
		{
			label = "edge:boolean-key-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", key = true, fields = {}, references = {}, sections = {} },
				},
			},
		},
		{
			label = "edge:empty-reference-list-allowed",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = { related = {} }, sections = {} },
				},
			},
		},
		{
			label = "edge:reference-object-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = { related = { path = "b.md" } }, sections = {} },
				},
			},
		},
		{
			label = "edge:status-whitespace-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = {}, sections = {}, status = { status = "not ready" } },
				},
			},
		},
		{
			label = "edge:status-empty-detail-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = {}, sections = {}, status = { status = "unknown", detail = "" } },
				},
			},
		},
		{
			label = "edge:section-line-zero-refused",
			value = {
				version = 1,
				target = "sample",
				documents = {
					{ path = "a.md", fields = {}, references = {}, sections = { { heading = "Summary", line = 0 } } },
				},
			},
		},
		{
			label = "edge:empty-problems-allowed",
			value = { version = 1, target = "sample", documents = {}, problems = {} },
		},
	}
end

local function changeFactsEdgeCases(): { Case }
	local function base(decisions: { any }): { [string]: unknown }
		return {
			behavior = "Updates behavior.",
			interfaces = {},
			constraints = {},
			decisions = decisions,
			open = {},
		}
	end
	local tooManyAnchors: { string } = {}
	for i = 1, 21 do
		table.insert(tooManyAnchors, `src/f{i}.luau`)
	end
	return {
		{ label = "edge:minimal-empty-lists", value = base({}) },
		{ label = "edge:decision-without-anchors", value = base({ { decision = "Keep it simple", reason = "Less code." } }) },
		{
			label = "edge:decision-with-path-glob-and-symbol-anchors",
			value = base({
				{
					decision = "Anchor everywhere",
					reason = "Covers files, globs, dotfiles, spaces, and symbols.",
					anchors = { "src/lib.luau", "src/lib.luau#greet", "docs/**/*.md", ".luaurc", "src/with spaces.luau#Sym" },
				},
			}),
		},
		{ label = "edge:empty-anchors-refused", value = base({ { decision = "Empty", reason = "Bad.", anchors = {} } }) },
		{ label = "edge:anchors-not-array-refused", value = base({ { decision = "String", reason = "Bad.", anchors = "src/a.luau" } }) },
		{ label = "edge:anchor-empty-string-refused", value = base({ { decision = "Blank", reason = "Bad.", anchors = { "" } } }) },
		{ label = "edge:anchor-absolute-refused", value = base({ { decision = "Abs", reason = "Bad.", anchors = { "/etc/hosts" } } }) },
		{ label = "edge:anchor-drive-refused", value = base({ { decision = "Drive", reason = "Bad.", anchors = { "C:/src/a.luau" } } }) },
		{ label = "edge:anchor-backslash-refused", value = base({ { decision = "Backslash", reason = "Bad.", anchors = { "src\\a.luau" } } }) },
		{ label = "edge:anchor-dotdot-refused", value = base({ { decision = "Escape", reason = "Bad.", anchors = { "../a.luau" } } }) },
		{ label = "edge:anchor-dot-segment-refused", value = base({ { decision = "Dot", reason = "Bad.", anchors = { "src/./a.luau" } } }) },
		{ label = "edge:anchor-trailing-hash-refused", value = base({ { decision = "EmptySym", reason = "Bad.", anchors = { "src/a.luau#" } } }) },
		{ label = "edge:anchor-leading-hash-refused", value = base({ { decision = "NoPath", reason = "Bad.", anchors = { "#Symbol" } } }) },
		{ label = "edge:anchor-bad-symbol-refused", value = base({ { decision = "BadSym", reason = "Bad.", anchors = { "src/a.luau#bad-sym" } } }) },
		{ label = "edge:anchor-double-hash-refused", value = base({ { decision = "DoubleHash", reason = "Bad.", anchors = { "src/a.luau#a#b" } } }) },
		{ label = "edge:anchor-brackets-refused", value = base({ { decision = "Brackets", reason = "Bad.", anchors = { "src/[0-9].luau" } } }) },
		{ label = "edge:anchor-starstar-in-segment-refused", value = base({ { decision = "BadGlob", reason = "Bad.", anchors = { "src/a**b.luau" } } }) },
		{ label = "edge:anchor-too-long-refused", value = base({ { decision = "Long", reason = "Bad.", anchors = { string.rep("a", 301) } } }) },
		{ label = "edge:anchors-too-many-refused", value = base({ { decision = "Many", reason = "Bad.", anchors = tooManyAnchors } }) },
		{ label = "edge:decision-extra-field-refused", value = base({ { decision = "Extra", reason = "Bad.", extra = true } }) },
	}
end

local function roleEdgeCases(): { Case }
	local cases = composedRoleCases()
	local extra: { Case } = {
		{ label = "edge:empty-tables-valid", value = baseRole() },
		{ label = "edge:empty-owns-glob-list", value = baseRole({ owns = { example = {} } }) },
		{ label = "edge:missing-reads-pack", value = baseRole({ reads = { targets = {} } }) },
		{ label = "edge:missing-forbids-vocab", value = baseRole({ forbids = { paths = {} } }) },
		{ label = "edge:glob-starstar-alone", value = baseRole({ reads = { targets = {}, pack = { "**", "a/**/b", ".gitignore", "..foo", "ab:c", "1:a" } } }) },
		{ label = "edge:glob-starstar-prefix", value = baseRole({ reads = { targets = {}, pack = { "a/b**" } } }) },
		{ label = "edge:glob-starstar-suffix", value = baseRole({ reads = { targets = {}, pack = { "a/**b" } } }) },
		{ label = "edge:glob-triple-star", value = baseRole({ reads = { targets = {}, pack = { "a/***" } } }) },
		{ label = "edge:glob-brackets", value = baseRole({ reads = { targets = {}, pack = { "a/[0-9].txt" } } }) },
		{ label = "edge:glob-braces", value = baseRole({ reads = { targets = {}, pack = { "a/{b,c}.txt" } } }) },
		{ label = "edge:glob-drive-prefix", value = baseRole({ reads = { targets = {}, pack = { "a:b" } } }) },
		{ label = "edge:glob-backslash", value = baseRole({ reads = { targets = {}, pack = { "a\\b" } } }) },
		{ label = "edge:glob-empty-segment", value = baseRole({ reads = { targets = {}, pack = { "a//b" } } }) },
		{ label = "edge:glob-dot-segment", value = baseRole({ reads = { targets = {}, pack = { "a/./b" } } }) },
		{ label = "edge:id-double-hyphen", value = baseRole({ id = "a--b" }) },
		{ label = "edge:id-trailing-hyphen", value = baseRole({ id = "a-" }) },
		{ label = "edge:id-single-letter", value = baseRole({ id = "a" }) },
	}
	for _, entry in extra do
		table.insert(cases, entry)
	end
	return cases
end

local function rolePartEdgeCases(): { Case }
	return {
		{ label = "edge:id-only", value = { id = "writer" } },
		{ label = "edge:missing-id", value = {} },
		{ label = "edge:reads-targets-only", value = { id = "writer", reads = { targets = { example = { "docs/**" } } } } },
		{ label = "edge:reads-pack-only-empty", value = { id = "writer", reads = { pack = {} } } },
		{ label = "edge:reads-empty", value = { id = "writer", reads = {} } },
		{ label = "edge:forbids-vocab-only", value = { id = "writer", forbids = { vocabulary = {} } } },
		{ label = "edge:forbids-empty", value = { id = "writer", forbids = {} } },
		{ label = "edge:reads-unknown-field", value = { id = "writer", reads = { extra = 1 } } },
		{ label = "edge:owns-without-reads-allowed", value = { id = "writer", owns = { example = { "docs/**" } }, reads = { targets = {}, pack = {} } } },
	}
end

local function launcherEdgeCases(): { Case }
	return {
		{ label = "edge:minimal", value = { id = "minimal", command = { "tool" }, spend = false } },
		{ label = "edge:empty-optional-arrays", value = { id = "min", command = { "tool" }, hardening = {}, unhardened = {}, upward = {}, spend = false } },
		{ label = "edge:empty-command", value = { id = "bad", command = {}, spend = false } },
		{ label = "edge:empty-arg-group", value = { id = "bad", command = { "tool", {} }, spend = false } },
		{ label = "edge:empty-arg-string", value = { id = "bad", command = { "" }, spend = false } },
		{ label = "edge:arg-object", value = { id = "bad", command = { { flag = "x" } }, spend = false } },
		{ label = "edge:empty-allow", value = { id = "bad", command = { "tool" }, allow = {}, spend = false } },
		{ label = "edge:allow-no-placeholder", value = { id = "bad", command = { "tool" }, allow = { "Bash(cmd)" }, spend = false } },
		{ label = "edge:bad-matches", value = { id = "bad", command = { "tool" }, matches = "exact", spend = false } },
		{ label = "edge:protocol-stream", value = { id = "ok", protocol = "stream", command = { "tool" }, spend = false } },
		{ label = "edge:protocol-acp", value = { id = "ok", protocol = "acp", command = { "tool" }, spend = false } },
		{ label = "edge:bad-protocol", value = { id = "bad", protocol = "http", command = { "tool" }, spend = false } },
		{ label = "edge:bad-slashes", value = { id = "bad", command = { "tool" }, slashes = "posix", spend = false } },
		{ label = "edge:missing-spend", value = { id = "bad", command = { "tool" } } },
		{ label = "edge:empty-reader", value = { id = "bad", command = { "tool" }, spend = false, reader = {} } },
		{ label = "edge:empty-reader-arg", value = { id = "bad", command = { "tool" }, spend = false, reader = { "" } } },
		{ label = "edge:empty-report", value = { id = "bad", command = { "tool" }, spend = false, report = {} } },
		{ label = "edge:empty-report-arg", value = { id = "bad", command = { "tool" }, spend = false, report = { "" } } },
		{ label = "edge:upward-missing-what", value = { id = "bad", command = { "tool" }, spend = false, upward = { { name = "AGENTS.md" } } } },
	}
end

local function policyEdgeCases(): { Case }
	return {
		{ label = "edge:empty-rules-with-remove", value = { id = "commits", version = "0.1.0", source = "layer", rules = {}, remove = { "ascii" } } },
		{ label = "edge:empty-rules-alone", value = { id = "commits", version = "0.1.0", source = "layer", rules = {} } },
		{ label = "edge:empty-remove", value = { id = "commits", version = "0.1.0", source = "layer", rules = {}, remove = {} } },
		{ label = "edge:rule-patch-without-check", value = { id = "commits", version = "0.1.0", source = "layer", rules = { { id = "header-length", max = 72 } } } },
		{ label = "edge:rule-array-element", value = { id = "commits", version = "0.1.0", source = "layer", rules = { { "header" } } } },
		{ label = "edge:rule-empty-object", value = { id = "commits", version = "0.1.0", source = "layer", rules = { {} } } },
		{ label = "edge:rule-bad-check-id", value = { id = "commits", version = "0.1.0", source = "layer", rules = { { id = "header", check = "Bad_Check" } } } },
		{ label = "edge:rule-non-boolean-off", value = { id = "commits", version = "0.1.0", source = "layer", rules = { { id = "ascii", off = "yes" } } } },
		{ label = "edge:bad-version", value = { id = "commits", version = "1.0", source = "layer", rules = {} } },
	}
end

local function baseWorkflow(nodes: { any }, patch: { [string]: unknown }?): { [string]: unknown }
	local wf: { [string]: unknown } = {
		id = "test",
		version = "0.1.0",
		start = if nodes[1] then nodes[1].id else "start",
		nodes = nodes,
	}
	if patch then
		for k, v in patch do
			wf[k] = v
		end
	end
	return wf
end

local function workflowEdgeCases(): { Case }
	local det = { id = "step", kind = "deterministic", run = "step" }
	local human = {
		id = "ask",
		kind = "human",
		question = "Continue?",
		options = { "yes" },
		on = { yes = "done" },
		policy = { chained = { when = "always", choose = "yes", ["else"] = "yes" } },
	}
	local doneNode = { id = "done", kind = "deterministic", run = "done" }
	return {
		{ label = "edge:minimal-standalone", value = baseWorkflow({ det }) },
		{ label = "edge:empty-inputs-and-limits", value = baseWorkflow({ det }, { inputs = {}, limits = {} }) },
		{
			label = "edge:workflow-id-double-and-trailing-hyphen",
			value = {
				id = "a--b",
				version = "0.1.0",
				start = "s-",
				nodes = { { id = "s-", kind = "deterministic", run = "r--1" } },
			},
		},
		{ label = "edge:input-bad-key-hyphen", value = baseWorkflow({ det }, { inputs = { ["bad-key"] = "string" } }) },
		{ label = "edge:input-unknown-type", value = baseWorkflow({ det }, { inputs = { count = "number" } }) },
		{ label = "edge:empty-nodes", value = baseWorkflow({}) },
		{ label = "edge:unknown-node-kind", value = baseWorkflow({ { id = "step", kind = "hybrid", run = "step" } }) },
		{ label = "edge:deterministic-with-retries", value = baseWorkflow({ { id = "step", kind = "deterministic", run = "step", retries = 1 } }) },
		{ label = "edge:gate-with-budget", value = baseWorkflow({ { id = "step", kind = "gate", run = "step", budget = { usd = 1 } } }) },
		{ label = "edge:agent-with-question", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", question = "Why?" } }) },
		{ label = "edge:human-with-run", value = baseWorkflow({ { id = "ask", kind = "human", run = "ask", question = "Go?", options = { "yes" }, on = { yes = "done" }, policy = { chained = { when = "always", choose = "yes", ["else"] = "yes" } } }, doneNode }) },
		{ label = "edge:human-with-next", value = baseWorkflow({ { id = "ask", kind = "human", next = "done", question = "Go?", options = { "yes" }, on = { yes = "done" }, policy = { chained = { when = "always", choose = "yes", ["else"] = "yes" } } }, doneNode }) },
		{ label = "edge:agent-retries-too-high", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", retries = 3 } }) },
		{ label = "edge:agent-retries-fractional", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", retries = 1.5 } }) },
		{ label = "edge:agent-allow-no-change-true", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", allowNoChange = true } }) },
		{ label = "edge:agent-allow-no-change-non-boolean", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", allowNoChange = "yes" } }) },
		{ label = "edge:deterministic-allow-no-change", value = baseWorkflow({ { id = "step", kind = "deterministic", run = "step", allowNoChange = true } }) },
		{ label = "edge:gate-allow-no-change", value = baseWorkflow({ { id = "step", kind = "gate", run = "step", allowNoChange = true } }) },
		{ label = "edge:agent-budget-negative-usd", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = { usd = -0.1 } } }) },
		{ label = "edge:agent-budget-zero-turns", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = { usd = 1, turns = 0 } } }) },
		{ label = "edge:agent-budget-zero-seconds", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = { usd = 1, seconds = 0 } } }) },
		{ label = "edge:agent-budget-placeholder-valid", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = "{brief.budget}" } }) },
		{ label = "edge:agent-budget-placeholder-empty", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = "{}" } }) },
		{ label = "edge:agent-budget-placeholder-bad-chars", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", budget = "{brief-budget}" } }) },
		{ label = "edge:agent-inputs-named-and-glob", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = { "brief", "diff", "transcripts", "docs/**" } } }) },
		{ label = "edge:agent-inputs-escape", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = { "../secret" } } }) },
		{ label = "edge:agent-inputs-backslash", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = { "docs\\a.md" } } }) },
		{ label = "edge:agent-inputs-absolute", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = { "/etc/hosts" } } }) },
		{ label = "edge:agent-inputs-drive", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = { "C:foo" } } }) },
		{ label = "edge:agent-inputs-empty", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", inputs = {} } }) },
		{ label = "edge:human-policy-interactive-forbidden", value = baseWorkflow({ { id = "ask", kind = "human", question = "Go?", options = { "yes" }, on = { yes = "done" }, policy = { interactive = { when = "always", choose = "yes", ["else"] = "yes" }, chained = { when = "always", choose = "yes", ["else"] = "yes" } } }, doneNode }) },
		{ label = "edge:human-policy-unknown-condition", value = baseWorkflow({ { id = "ask", kind = "human", question = "Go?", options = { "yes" }, on = { yes = "done" }, policy = { chained = { when = "sometimes", choose = "yes", ["else"] = "yes" } } }, doneNode }) },
		{ label = "edge:human-valid-minimal", value = baseWorkflow({ human, doneNode }) },
		{ label = "edge:history-bad-value", value = baseWorkflow({ { id = "step", kind = "deterministic", run = "step", history = "full" } }) },
		{ label = "edge:limits-visits-fractional-valid", value = baseWorkflow({ det }, { limits = { visits = 1.5 } }) },
		{ label = "edge:limits-visits-zero", value = baseWorkflow({ det }, { limits = { visits = 0 } }) },
		{ label = "edge:override-minimal", value = { extends = "base-workflow" } },
		{ label = "edge:override-partial-budget-patch", value = { extends = "base-workflow", patch = { work = { budget = { turns = 25 } } } } },
		{ label = "edge:override-empty-patch-add-remove", value = { extends = "base-workflow", patch = {}, add = {}, remove = {} } },
		{ label = "edge:override-with-nodes-refused", value = { extends = "base-workflow", nodes = {} } },
		{ label = "edge:override-patch-unknown-field", value = { extends = "base-workflow", patch = { work = { extra = 1 } } } },
		{ label = "edge:override-empty-extends", value = { extends = "" } },
		{ label = "edge:override-remove-non-array", value = { extends = "base-workflow", remove = { a = 1 } } },
		{ label = "edge:override-patch-array", value = { extends = "base-workflow", patch = { "work" } } },
		{ label = "edge:gate-command-list", value = baseWorkflow({ { id = "check", kind = "gate", run = { "lune", "run", "{limen}/plugs/comments.luau", "{snapshot}" } } }) },
		{ label = "edge:gate-with-claim", value = baseWorkflow({ { id = "check", kind = "gate", run = { "lune", "run", "{limen}/plugs/comments.luau", "{snapshot}" }, claim = "Every comment holds" } }) },
		{ label = "edge:gate-with-empty-claim", value = baseWorkflow({ { id = "check", kind = "gate", run = "check", claim = "" } }) },
		{ label = "edge:deterministic-with-claim", value = baseWorkflow({ { id = "step", kind = "deterministic", run = "step", claim = "Only gates have claims" } }) },
		{ label = "edge:agent-with-claim", value = baseWorkflow({ { id = "step", kind = "agent", run = "step", claim = "Only gates have claims" } }) },
		{ label = "edge:gate-command-empty-list", value = baseWorkflow({ { id = "check", kind = "gate", run = {} } }) },
		{ label = "edge:gate-command-empty-string", value = baseWorkflow({ { id = "check", kind = "gate", run = { "lune", "" } } }) },
		{ label = "edge:deterministic-command-list", value = baseWorkflow({ { id = "step", kind = "deterministic", run = { "lune", "run", "a.luau" } } }) },
		{ label = "edge:agent-command-list", value = baseWorkflow({ { id = "step", kind = "agent", run = { "lune", "run", "a.luau" } } }) },
	}
end

local function snapshotEdgeCases(): { Case }
	local minimal: { [string]: unknown } = {
		version = 1,
		run = "run-1",
		node = "comments",
		attempt = 1,
		changed = {},
		paths = {},
		policies = {},
	}
	local function with(patch: { [string]: unknown }): { [string]: unknown }
		local copy = table.clone(minimal)
		for k, v in patch do
			copy[k] = v
		end
		return copy
	end
	return {
		{ label = "edge:minimal-snapshot", value = minimal },
		{ label = "edge:version-2-refused", value = with({ version = 2 }) },
		{ label = "edge:attempt-zero-refused", value = with({ attempt = 0 }) },
		{ label = "edge:attempt-fractional-refused", value = with({ attempt = 1.5 }) },
		{ label = "edge:bad-node-id", value = with({ node = "Bad_Node" }) },
		{ label = "edge:changed-short-code", value = with({ changed = { { code = "M", path = "a.luau" } } }) },
		{ label = "edge:changed-long-code", value = with({ changed = { { code = "MMM", path = "a.luau" } } }) },
		{ label = "edge:changed-empty-path", value = with({ changed = { { code = " M", path = "" } } }) },
		{ label = "edge:changed-with-spaces", value = with({ changed = { { code = "??", path = "dir/with spaces/file.luau" } } }) },
		{ label = "edge:paths-empty-string", value = with({ paths = { "" } }) },
		{ label = "edge:role-empty-lists", value = with({ role = { id = "engineer", owns = {}, reads = { targets = {}, pack = {} }, forbids = { paths = {}, vocabulary = {} }, exposes = {} } }) },
		{ label = "edge:role-bad-glob", value = with({ role = { id = "engineer", owns = { "../escape" }, reads = { targets = {}, pack = {} }, forbids = { paths = {}, vocabulary = {} }, exposes = {} } }) },
		{ label = "edge:policy-bad-key", value = with({ policies = { Bad_Key = { kind = "commits", layers = {}, rules = {} } } }) },
		{ label = "edge:policy-empty-layers-and-rules", value = with({ policies = { commits = { kind = "commits", layers = {}, rules = {} } } }) },
		{ label = "edge:empty-worktree-refused", value = with({ worktree = "" }) },
		{ label = "edge:empty-plan-refused", value = with({ plan = "" }) },
		{ label = "edge:allow-no-change-false", value = with({ allowNoChange = false }) },
		{ label = "edge:allow-no-change-non-boolean", value = with({ allowNoChange = "yes" }) },
		{ label = "edge:flags-empty-list-allowed", value = with({ flags = {} }) },
		{ label = "edge:flags-empty-string-refused", value = with({ flags = { "" } }) },
		{
			label = "edge:receiver-minimal",
			value = with({
				receiver = {
					node = "document",
					role = { id = "writer", owns = {}, reads = { targets = {}, pack = {} }, forbids = { paths = {}, vocabulary = {} }, exposes = {} },
					inputs = {},
					roles = {},
				},
			}),
		},
		{
			label = "edge:receiver-bad-node",
			value = with({
				receiver = {
					node = "Bad_Node",
					role = { id = "writer", owns = {}, reads = { targets = {}, pack = {} }, forbids = { paths = {}, vocabulary = {} }, exposes = {} },
					inputs = {},
					roles = {},
				},
			}),
		},
		{ label = "edge:seen-empty-files-allowed", value = with({ seen = { dir = "/tmp/inputs", files = {} } }) },
		{ label = "edge:seen-empty-dir-refused", value = with({ seen = { dir = "", files = { "brief.md" } } }) },
	}
end

local EVERY_SESSION_EVENTS: { Case } = {
	{
		label = "session-event:init",
		value = {
			at = "2026-12-22T11:20:39Z",
			seq = 1,
			kind = "init",
			init = {
				tools = {
					{ name = "read_file" },
					{ name = "ping", server = "srv" },
				},
				mcpServers = {
					{ name = "srv", status = "connected" },
				},
				skills = { "skill-a" },
				commands = { "/help" },
				plugins = { "user-plugin" },
				builtins = { "core@builtin" },
				agents = { "research" },
				model = "example-model",
				session = "session-001",
				memory = "/tmp/memory",
				cwd = "/tmp/work",
			},
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:call",
		value = {
			at = "2026-12-22T11:20:40Z",
			seq = 2,
			kind = "call",
			id = "call-1",
			server = "srv",
			tool = "read_file",
			input = { path = "src/main.luau" },
			paths = { "src/main.luau" },
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:result",
		value = {
			at = "2026-12-22T11:20:41Z",
			seq = 3,
			kind = "result",
			id = "call-1",
			text = "return true\n",
			isError = false,
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:text",
		value = {
			at = "2026-12-22T11:20:42Z",
			seq = 4,
			kind = "text",
			text = "All checks passed.",
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:thought",
		value = {
			at = "2026-12-22T11:20:42Z",
			seq = 5,
			kind = "thought",
			text = "Checking the changes first.",
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:plan",
		value = {
			at = "2026-12-22T11:20:42Z",
			seq = 6,
			kind = "plan",
			entries = {
				{ content = "Read packet", status = "completed", priority = "high" },
				{ content = "Run tests", status = "in_progress" },
			},
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:usage",
		value = {
			at = "2026-12-22T11:20:42Z",
			seq = 7,
			kind = "usage",
			used = 12000,
			size = 200000,
			cost = { amount = 0.025, currency = "USD" },
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:permission",
		value = {
			at = "2026-12-22T11:20:42Z",
			seq = 8,
			kind = "permission",
			id = "call-2",
			tool = "run_command",
			toolKind = "execute",
			command = "lune run tests/only acp",
			paths = { "src/main.luau" },
			decision = "allow",
			optionId = "allow_once",
			reason = "matches allowed command",
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:scratch",
		value = {
			at = "2026-12-22T11:20:43Z",
			seq = 5,
			kind = "scratch",
			path = "~/.example/scratch/1",
		} :: schema.SessionEvent,
	},
	{
		label = "session-event:done",
		value = {
			at = "2026-12-22T11:20:44Z",
			seq = 6,
			kind = "done",
			ok = false,
			output = "stopped",
			cost = 0.25,
			turns = 2,
			reason = "refused a command",
			timedOut = false,
			exhausted = false,
			unstarted = false,
			interrupted = false,
			refused = true,
			refusedCommands = { "rm -rf /" },
			refusedPaths = { "/etc/passwd" },
		} :: schema.SessionEvent,
	},
}

local function sessionEventEdgeCases(): { Case }
	return {
		{
			label = "edge:bad-timestamp",
			value = { at = "not-a-time", seq = 1, kind = "text", text = "hi" },
		},
		{
			label = "edge:seq-zero",
			value = { at = "2026-12-22T11:20:39Z", seq = 0, kind = "text", text = "hi" },
		},
		{
			label = "edge:unknown-kind",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "other" },
		},
		{
			label = "edge:init-minimal-without-model",
			value = {
				at = "2026-12-22T11:20:39Z",
				seq = 1,
				kind = "init",
				init = {
					tools = {},
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
					cwd = "",
				},
			},
		},
		{
			label = "edge:init-empty-model-refused",
			value = {
				at = "2026-12-22T11:20:39Z",
				seq = 1,
				kind = "init",
				init = {
					tools = {},
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
					model = "",
					cwd = "",
				},
			},
		},
		{
			label = "edge:init-empty-session-refused",
			value = {
				at = "2026-12-22T11:20:39Z",
				seq = 1,
				kind = "init",
				init = {
					tools = {},
					skills = {},
					commands = {},
					plugins = {},
					builtins = {},
					agents = {},
					session = "",
					cwd = "",
				},
			},
		},
		{
			label = "edge:call-empty-input-and-paths",
			value = {
				at = "2026-12-22T11:20:39Z",
				seq = 2,
				kind = "call",
				id = "c1",
				tool = "ping",
				input = {},
				paths = {},
			},
		},
		{
			label = "edge:done-negative-cost",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "done", ok = true, output = "", cost = -0.1, turns = 0 },
		},
		{
			label = "edge:done-fractional-turns",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "done", ok = true, output = "", cost = 0, turns = 1.5 },
		},
		{
			label = "edge:done-empty-refused-commands",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "done", ok = false, output = "", cost = 0, turns = 1, refusedCommands = {} },
		},
		{
			label = "edge:text-empty-allowed",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "text", text = "" },
		},
		{
			label = "edge:thought-empty-allowed",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "thought", text = "" },
		},
		{
			label = "edge:plan-empty-entries-allowed",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "plan", entries = {} },
		},
		{
			label = "edge:plan-empty-status-refused",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "plan", entries = { { content = "a", status = "" } } },
		},
		{
			label = "edge:usage-without-cost",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "usage", used = 0, size = 100000 },
		},
		{
			label = "edge:usage-negative-used-refused",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "usage", used = -1, size = 100000 },
		},
		{
			label = "edge:usage-fractional-size-refused",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "usage", used = 10, size = 100.5 },
		},
		{
			label = "edge:permission-minimal-reject",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "permission", paths = {}, decision = "reject" },
		},
		{
			label = "edge:permission-bad-decision-refused",
			value = { at = "2026-12-22T11:20:39Z", seq = 1, kind = "permission", paths = {}, decision = "maybe" },
		},
	}
end

local function workspaceEdgeCases(): { Case }
	return {
		{
			label = "edge:minimal-without-id",
			value = { targets = { { path = "../proj" } } },
		},
		{
			label = "edge:empty-targets-refused",
			value = { targets = {} },
		},
		{
			label = "edge:empty-path-refused",
			value = { targets = { { path = "" } } },
		},
		{
			label = "edge:bad-id-refused",
			value = { targets = { { path = "../proj", id = "Bad_Id" } } },
		},
		{
			label = "edge:extra-entry-field-refused",
			value = { targets = { { path = "../proj", extra = true } } },
		},
	}
end

local function runsReportEdgeCases(): { Case }
	return {
		{
			label = "edge:empty-report-without-filters",
			value = {
				version = 1,
				records = 0,
				unreadable = 0,
				rows = {},
				missingFields = {},
			},
		},
		{
			label = "edge:row-with-unknown-optional-metrics",
			value = {
				version = 1,
				records = 1,
				unreadable = 0,
				rows = {
					{
						role = "engineer",
						launcher = "unknown",
						model = "default",
						runs = 1,
						accepted = 0,
						firstAttemptPasses = 0,
						passedCount = 0,
						gateFailures = {},
						costCount = 0,
						turnsCount = 0,
						implementMinutesCount = 0,
					},
				},
				missingFields = {},
			},
		},
		{
			label = "edge:wrong-version-refused",
			value = {
				version = 2,
				records = 0,
				unreadable = 0,
				rows = {},
				missingFields = {},
			},
		},
		{
			label = "edge:zero-runs-row-refused",
			value = {
				version = 1,
				records = 1,
				unreadable = 0,
				rows = {
					{
						role = "engineer",
						launcher = "client-a",
						model = "default",
						runs = 0,
						accepted = 0,
						firstAttemptPasses = 0,
						passedCount = 0,
						gateFailures = {},
						costCount = 0,
						turnsCount = 0,
						implementMinutesCount = 0,
					},
				},
				missingFields = {},
			},
		},
		{
			label = "edge:negative-cost-refused",
			value = {
				version = 1,
				records = 1,
				unreadable = 0,
				rows = {
					{
						role = "engineer",
						launcher = "client-a",
						model = "default",
						runs = 1,
						accepted = 0,
						firstAttemptPasses = 0,
						passedCount = 0,
						gateFailures = {},
						totalCost = -0.1,
						costCount = 1,
						turnsCount = 0,
						implementMinutesCount = 0,
					},
				},
				missingFields = {},
			},
		},
		{
			label = "edge:zero-missing-field-count-refused",
			value = {
				version = 1,
				records = 1,
				unreadable = 0,
				rows = {},
				missingFields = {
					{ field = "brief.role", records = 0, rows = 1 },
				},
			},
		},
	}
end

local function coordinateEdgeCases(): { Case }
	return {
		{
			label = "edge:single-target-minimal-empty-sections",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						id = "example-beta",
						path = "/tmp/beta/.limen/limen.json",
						checkout = "/tmp/beta",
						running = {},
						waiting = {},
						unlanded = {},
						queued = {},
					},
				},
			},
		},
		{
			label = "edge:failed-target-without-id",
			value = {
				version = 1,
				targets = {
					{
						ok = false,
						path = "../broken",
						error = "missing target file",
					},
				},
			},
		},
		{
			label = "edge:wrong-version-refused",
			value = {
				version = 2,
				targets = {},
			},
		},
		{
			label = "edge:bad-running-standing-refused",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						id = "example",
						path = "../example",
						checkout = "/tmp/example",
						running = { { id = "r1", standing = "waiting" } },
						waiting = {},
						unlanded = {},
						queued = {},
					},
				},
			},
		},
		{
			label = "edge:zero-document-total-refused",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						id = "example",
						path = "../example",
						checkout = "/tmp/example",
						running = {},
						waiting = {},
						unlanded = {},
						queued = {},
						documents = { { kind = "example/report", total = 0 } },
					},
				},
			},
		},
		{
			label = "edge:empty-byStatus-refused",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						id = "example",
						path = "../example",
						checkout = "/tmp/example",
						running = {},
						waiting = {},
						unlanded = {},
						queued = {},
						documents = { { kind = "example/report", total = 1, byStatus = {} } },
					},
				},
			},
		},
		{
			label = "edge:mixed-ok-true-and-error-refused",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						path = "../broken",
						error = "wrong branch",
					},
				},
			},
		},
		{
			label = "edge:whitespace-status-key-refused",
			value = {
				version = 1,
				targets = {
					{
						ok = true,
						id = "example",
						path = "../example",
						checkout = "/tmp/example",
						running = {},
						waiting = {},
						unlanded = {},
						queued = {},
						documents = { { kind = "example/report", total = 1, byStatus = { ["bad status"] = 1 } } },
					},
				},
			},
		},
	}
end

-- Formats covered by the agreement suite. Append new formats here as schemas land.
local FORMATS: { Format } = {
	{
		name = "target",
		schema = "target.json",
		validate = schema.validate.target,
		files = targetFiles,
		cases = targetEdgeCases,
		everyFields = {
			{ label = "target", value = EVERY_TARGET },
		},
		luauOnly = {
			{
				name = "target-bin-directories-exist",
				why = "JSON Schema validates one target document in isolation and cannot check that every directory listed in bin exists on disk.",
				value = {
					id = "missing-bin",
					path = ".",
					pack = "base@0.2.0",
					bin = { "no-such-bin-directory-for-agreement" },
				},
				luauRefuses = function(): (boolean, string)
					local file = `{runtime.tempDir()}/limen-agreement-missing-bin-{string.sub(runtime.sha256(tostring(os.clock())), 1, 8)}.json`
					runtime.writeFile(
						file,
						runtime.jsonEncode({
							id = "missing-bin",
							path = ".",
							pack = "base@0.2.0",
							bin = { "no-such-bin-directory-for-agreement" },
						})
					)
					local target, issues = schema.load.target(file)
					runtime.removeFile(file)
					return target == nil and #issues > 0, joined(issues)
				end,
			},
		},
	},
	{
		name = "pack",
		schema = "pack.json",
		validate = schema.validate.pack,
		files = packFiles,
		cases = packEdgeCases,
		everyFields = {
			{ label = "pack", value = EVERY_PACK },
		},
		luauOnly = {
			{
				name = "pack-referenced-files-exist",
				why = "JSON Schema validates one pack.json document in isolation and cannot check that referenced role/policy/template/workflow/launcher files exist on disk or satisfy cross-layer extends/remove/id invariants.",
				file = "tests/fixtures/invalid/missing-role-file/pack.json",
				singleFileGap = false,
				luauRefuses = function(): (boolean, string)
					local loaded, issues = schema.load.pack("tests/fixtures/invalid/missing-role-file", { person = false })
					return loaded == nil, joined(issues)
				end,
			},
		},
	},
	{
		name = "role",
		schema = "role.json",
		validate = schema.validate.role,
		files = roleFiles,
		cases = roleEdgeCases,
		everyFields = {
			{ label = "role", value = EVERY_ROLE },
		},
		luauOnly = {
			{
				name = "role-owns-requires-reads",
				why = "A whole role owning files in a target must also declare reads.targets for that same dynamic target id; JSON Schema Draft 2020-12 cannot require every dynamic key of one object (owns) to exist in another object (reads.targets).",
				file = "tests/fixtures/invalid/empty-reads/roles/technical-writer.json",
				singleFileGap = true,
			},
		},
	},
	{
		name = "rolePart",
		schema = "role.json",
		pointer = "/$defs/part",
		validate = schema.validate.rolePart,
		files = roleFiles,
		cases = rolePartEdgeCases,
		everyFields = {
			{ label = "rolePart (all fields)", value = EVERY_ROLE },
			{ label = "rolePart (partial overlay)", value = { id = "example-part", reads = { targets = { example = { "docs/**" } } }, forbids = { vocabulary = { "secret" } } } },
		},
		luauOnly = {},
	},
	{
		name = "launcher",
		schema = "launcher.json",
		validate = schema.validate.launcher,
		files = launcherFiles,
		cases = launcherEdgeCases,
		everyFields = {
			{ label = "launcher", value = EVERY_LAUNCHER },
		},
		luauOnly = {},
	},
	{
		name = "kind",
		schema = "kind.json",
		validate = schema.validate.kind,
		files = kindFiles,
		cases = kindEdgeCases,
		everyFields = {
			{ label = "kind", value = EVERY_KIND },
		},
		luauOnly = {
			{
				name = "kind-frontmatter-schema-valid",
				why = "schemas/kind.json accepts any JSON object for schema; runtime kind loading audits it with the JSON Schema 2020-12 checker and refuses unsupported keywords.",
				value = {
					version = "1.0.0",
					schema = { type = "object", properties = { link = { type = "string", format = "uri" } } },
					sections = {},
				},
				luauRefuses = function(): (boolean, string)
					local issues = schema.kind.check({
						version = "1.0.0",
						schema = { type = "object", properties = { link = { type = "string", format = "uri" } } },
						sections = {},
					})
					return #issues > 0, joined(issues)
				end,
			},
			{
				name = "kind-unique-section-headings",
				why = "JSON Schema cannot enforce uniqueness of a single field (heading) across distinct section objects.",
				value = {
					version = "1.0.0",
					schema = { type = "object" },
					sections = {
						{ heading = "Summary", required = true },
						{ heading = "Summary", required = false },
					},
				},
				luauRefuses = function(): (boolean, string)
					local issues = schema.kind.check({
						version = "1.0.0",
						schema = { type = "object" },
						sections = {
							{ heading = "Summary", required = true },
							{ heading = "Summary", required = false },
						},
					})
					return #issues > 0, joined(issues)
				end,
			},
		},
	},
	{
		name = "policy",
		schema = "policy.json",
		validate = schema.validate.policy,
		files = policyFiles,
		cases = policyEdgeCases,
		everyFields = {
			{ label = "policy", value = EVERY_POLICY },
		},
		luauOnly = {
			{
				name = "policy-lua-patterns",
				why = "Policy forbid patterns are Lua patterns rather than ECMA-262 regular expressions; JSON Schema treats them as strings and cannot check Lua pattern syntax.",
				value = {
					id = "commits",
					version = "0.1.0",
					source = "test",
					rules = {
						{
							id = "bad-pattern",
							check = "forbid",
							patterns = { { pattern = "[unclosed", detail = "a broken pattern" } },
						},
					},
				},
				luauRefuses = function(): (boolean, string)
					local issues = commitRules.validate({
						kind = "commits",
						layers = {},
						rules = {
							{
								id = "bad-pattern",
								check = "forbid",
								patterns = { { pattern = "[unclosed", detail = "a broken pattern" } },
							},
						},
					})
					return #issues > 0, joined(issues)
				end,
			},
			{
				name = "policy-evaluator-checks-and-fields",
				why = "Each policy kind's evaluator validates that check names a registered check and that evaluator-specific fields have the required keys and types; policy.json is kind-neutral and accepts open evaluator fields.",
				value = {
					id = "commits",
					version = "0.1.0",
					source = "test",
					rules = { { id = "unknown", check = "no-such-check" } },
				},
				luauRefuses = function(): (boolean, string)
					local issues = commitRules.validate({
						kind = "commits",
						layers = {},
						rules = { { id = "unknown", check = "no-such-check" } },
					})
					return #issues > 0, joined(issues)
				end,
			},
			{
				name = "policy-layer-composition-invariants",
				why = "Single-file JSON Schema cannot check unique rule ids within a layer, that a rule without check patches a lower layer's rule, or that remove ids exist in a lower layer without also being defined in rules.",
				file = "tests/fixtures/valid/layered-pack/policies/commits.json",
				singleFileGap = false,
				luauRefuses = function(): (boolean, string)
					local dir = `{runtime.tempDir()}/limen-agreement-policy-{string.sub(runtime.sha256(tostring(os.clock())), 1, 8)}`
					if runtime.isDir(dir) then
						runtime.removeDir(dir)
					end
					runtime.makeDir(dir)
					runtime.makeDir(`{dir}/policies`)
					runtime.writeFile(`{dir}/pack.json`, runtime.jsonEncode({
						id = "orphan-policy",
						version = "0.1.0",
						extends = runtime.jsonArray({}),
						roles = runtime.jsonArray({}),
						policies = { commits = "policies/commits.json" },
					}))
					runtime.writeFile(`{dir}/policies/commits.json`, runtime.readFile("tests/fixtures/valid/layered-pack/policies/commits.json"))
					local loaded, issues = schema.load.pack(dir, { person = false })
					runtime.removeDir(dir)
					return loaded == nil and #issues > 0, joined(issues)
				end,
			},
		},
	},
	{
		name = "workflow",
		schema = "workflow.json",
		validate = validateWorkflow,
		files = workflowFiles,
		cases = workflowEdgeCases,
		everyFields = {
			{
				label = "workflow (standalone)",
				value = EVERY_WORKFLOW,
				luauOnlyOmissions = {
					["workflow.nodes[1].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[2].receives"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[2].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[3].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[4].receives"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[5].receives"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[5].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.nodes[6].receives"] = "workflow-handoff-matches-receives-and-order",
				},
			},
			{
				label = "workflow (override)",
				value = EVERY_WORKFLOW_OVERRIDE,
				luauOnlyOmissions = {
					["workflow.start"] = "workflow-all-nodes-reachable",
					["workflow.add"] = "workflow-edge-targets-exist",
					["workflow.add[1].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[2].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[3].receives"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[3].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[4].receives"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[4].handoff"] = "workflow-handoff-matches-receives-and-order",
					["workflow.add[5].receives"] = "workflow-handoff-matches-receives-and-order",
				},
			},
		},
		luauOnly = {
			{
				name = "workflow-unique-node-ids",
				why = "JSON Schema uniqueItems checks whole-object equality and cannot forbid two distinct node objects from sharing the same id.",
				value = {
					id = "dup-ids",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "one", next = "b" },
						{ id = "b", kind = "deterministic", run = "two" },
						{ id = "a", kind = "deterministic", run = "three" },
					},
				},
			},
			{
				name = "workflow-edge-targets-exist",
				why = "start, finally, next, onFail, checks, on, and handoff.to must name existing node ids in nodes; JSON Schema cannot cross-reference dynamic ids across array elements.",
				value = {
					id = "dangling-edge",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "a", next = "nowhere" },
					},
				},
			},
			{
				name = "workflow-checks-valid-and-exclusive",
				why = "Each id in an agent node's checks must name a gate or deterministic node and cannot be shared by two agent nodes; JSON Schema cannot look up a target node's kind or enforce cross-node exclusivity.",
				value = {
					id = "bad-check",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "agent", run = "a", checks = { "b" }, next = "b" },
						{ id = "b", kind = "agent", run = "b" },
					},
				},
			},
			{
				name = "workflow-human-options-match-on-and-policy",
				why = "On a human node, on keys must equal options and policy.chained.choose and else must appear in options; JSON Schema cannot bind keys or sibling values to dynamic array elements.",
				value = {
					id = "bad-options",
					version = "0.1.0",
					start = "ask",
					nodes = {
						{
							id = "ask",
							kind = "human",
							question = "Go?",
							options = { "yes", "no" },
							on = { yes = "done" },
							policy = { chained = { when = "always", choose = "maybe", ["else"] = "no" } },
						},
						{ id = "done", kind = "deterministic", run = "done" },
					},
				},
			},
			{
				name = "workflow-handoff-matches-receives-and-order",
				why = "A handoff's receiver must list the sender in receives and be reachable after it along graph edges, and every receives entry must match a sender's handoff.to; JSON Schema cannot check symmetric cross-node references or graph order.",
				value = {
					id = "bad-handoff",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "a", handoff = { to = "b", schema = "change-facts" }, next = "b" },
						{ id = "b", kind = "agent", run = "b" },
					},
				},
			},
			{
				name = "workflow-all-nodes-reachable",
				why = "Every node must be reachable from start or finally through next, onFail, on, and checks edges; graph reachability cannot be expressed in JSON Schema.",
				value = {
					id = "unreachable",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "a" },
						{ id = "orphan", kind = "deterministic", run = "orphan" },
					},
				},
			},
			{
				name = "workflow-cycle-requires-visit-limit",
				why = "A workflow whose edges form a cycle must declare limits.visits; directed cycle detection cannot be expressed in JSON Schema.",
				value = {
					id = "cycle",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "a", next = "b" },
						{ id = "b", kind = "deterministic", run = "b", next = "a" },
					},
				},
			},
			{
				name = "workflow-implementations-and-handoff-schemas-exist",
				why = "Every run must name a registered implementation of its node kind, report must name a registered renderer, and handoff.schema must exist under schemas/handoffs/; JSON Schema cannot query the runtime registry or filesystem.",
				value = {
					id = "missing-impl",
					version = "0.1.0",
					start = "a",
					nodes = {
						{ id = "a", kind = "deterministic", run = "no-such-impl" },
					},
				},
				luauRefuses = function(): (boolean, string)
					local registry = workflow.implementations()
					work.register(registry)
					local wf, issues = workflow.validate({
						id = "missing-impl",
						version = "0.1.0",
						start = "a",
						nodes = {
							{ id = "a", kind = "deterministic", run = "no-such-impl" },
						},
					}, registry, ".")
					return wf == nil and #issues > 0, joined(issues)
				end,
			},
			{
				name = "workflow-placeholders-resolve-at-runtime",
				why = "What a {brief.role} or {brief.budget} placeholder names in run state or inputs cannot be verified by JSON Schema without executing the workflow.",
				value = {
					id = "unresolved-placeholder",
					version = "0.1.0",
					start = "work",
					nodes = {
						{ id = "work", kind = "agent", run = "work", role = "{missing.role}", budget = "{missing.budget}" },
					},
				},
				luauRefuses = function(): (boolean, string)
					local resolved = workflowResolve.node(
						{ id = "work", kind = "agent", run = "work", role = "{missing.role}", budget = "{missing.budget}" },
						{},
						{}
					)
					local budgetUnresolved = typeof(resolved.budget) == "string"
					local roleUnresolved = string.find(resolved.role, "{", 1, true) ~= nil
					return budgetUnresolved and roleUnresolved, `role={resolved.role}, budget={tostring(resolved.budget)}`
				end,
			},
			{
				name = "workflow-override-composition-invariants",
				why = "An override's extends target must exist without cycles, patch and remove ids must exist in the base and stay disjoint, patch cannot rename a node, add ids cannot collide with the base, and the composed graph must validate; single-document JSON Schema cannot load or compose the base workflow.",
				value = {
					extends = "base-workflow",
					patch = { ["no-such-node"] = { retries = 1 } },
				},
			},
		},
	},
	{
		name = "snapshot",
		schema = "snapshot.json",
		validate = schema.validate.snapshot,
		files = snapshotFiles,
		cases = snapshotEdgeCases,
		everyFields = {
			{ label = "snapshot", value = EVERY_SNAPSHOT },
		},
		luauOnly = {},
	},
	{
		name = "runEvent",
		schema = "run-event.json",
		validate = schema.validate.runEvent,
		files = runEventFiles,
		cases = runEventEdgeCases,
		everyFields = EVERY_RUN_EVENTS,
		luauOnly = {},
	},
	{
		name = "sessionEvent",
		schema = "session-event.json",
		validate = schema.validate.sessionEvent,
		files = sessionEventFiles,
		cases = sessionEventEdgeCases,
		everyFields = EVERY_SESSION_EVENTS,
		luauOnly = {},
	},
	{
		name = "activeRuns",
		schema = "active-runs.json",
		validate = schema.validate.activeRuns,
		files = activeRunsFiles,
		cases = activeRunsEdgeCases,
		everyFields = {
			{ label = "activeRuns", value = EVERY_ACTIVE_RUNS },
		},
		luauOnly = {},
	},
	{
		name = "catalog",
		schema = "catalog.json",
		validate = schema.validate.catalog,
		files = catalogFiles,
		cases = catalogEdgeCases,
		everyFields = {
			{ label = "catalog", value = EVERY_CATALOG },
		},
		luauOnly = {},
	},
	{
		name = "finding",
		schema = "finding.json",
		validate = schema.validate.finding,
		files = findingFiles,
		cases = findingEdgeCases,
		everyFields = {
			{ label = "finding", value = EVERY_FINDING },
		},
		luauOnly = {},
	},
	{
		name = "documents",
		schema = "documents.json",
		validate = schema.validate.documents,
		files = documentsFiles,
		cases = documentsEdgeCases,
		everyFields = {
			{ label = "documents", value = EVERY_DOCUMENTS },
		},
		luauOnly = {},
	},
	{
		name = "changeFacts",
		schema = "handoffs/change-facts.json",
		validate = schema.validate.changeFacts,
		files = changeFactsFiles,
		cases = changeFactsEdgeCases,
		everyFields = {
			{ label = "changeFacts", value = EVERY_CHANGE_FACTS },
		},
		luauOnly = {},
	},
	{
		name = "workspace",
		schema = "workspace.json",
		validate = schema.validate.workspace,
		files = workspaceFiles,
		cases = workspaceEdgeCases,
		everyFields = {
			{ label = "workspace", value = EVERY_WORKSPACE },
		},
		luauOnly = {},
	},
	{
		name = "coordinate",
		schema = "coordinate.json",
		validate = schema.validate.coordinate,
		files = coordinateFiles,
		cases = coordinateEdgeCases,
		everyFields = {
			{ label = "coordinate", value = EVERY_COORDINATE },
		},
		luauOnly = {},
	},
	{
		name = "runsReport",
		schema = "runs-report.json",
		validate = schema.validate.runsReport,
		files = runsReportFiles,
		cases = runsReportEdgeCases,
		everyFields = {
			{ label = "runsReport", value = EVERY_RUNS_REPORT },
		},
		luauOnly = {},
	},
}

type SchemaNode = { [string]: any }
type SchemaEntry = {
	node: SchemaNode,
	doc: SchemaNode,
}
type PathStep = string | number

local function sortedKeys(map: { [string]: any }): { string }
	local keys: { string } = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

local function cloneValue(value: unknown): unknown
	if typeof(value) ~= "table" then
		return value
	end
	local copy: { [any]: unknown } = {}
	for k, v in value :: { [any]: unknown } do
		copy[k] = cloneValue(v)
	end
	return copy
end

local function withoutField(root: unknown, path: { PathStep }, field: string): unknown
	local copy = cloneValue(root)
	local current: any = copy
	for _, step in path do
		current = current[step]
	end
	current[field] = nil
	return copy
end

local function formatPath(rootName: string, path: { PathStep }, field: string): string
	local out = rootName
	for _, step in path do
		if typeof(step) == "number" then
			out ..= `[{step}]`
		else
			out ..= `.{step}`
		end
	end
	return `{out}.{field}`
end

local function indexById(loaded: { [string]: SchemaNode }): { [string]: SchemaNode }
	local byId: { [string]: SchemaNode } = {}
	for key, entry in loaded do
		if typeof(entry["$id"]) == "string" and entry["$id"] ~= "" then
			byId[entry["$id"] :: string] = entry
		end
		if string.sub(key, 1, #checker.ID_PREFIX) == checker.ID_PREFIX then
			if byId[key] == nil then
				byId[key] = entry
			end
		elseif key ~= "" then
			local fromKey = checker.ID_PREFIX .. string.gsub(key, "\\", "/")
			if byId[fromKey] == nil then
				byId[fromKey] = entry
			end
		end
	end
	return byId
end

local function resolveRefUri(baseId: string?, uriPart: string): string?
	if uriPart == "" then
		return baseId
	end
	if string.match(uriPart, "^[a-zA-Z][a-zA-Z0-9+%.%-]*:") then
		return uriPart
	end
	if not baseId then
		return nil
	end
	local scheme, basePath = string.match(baseId, "^([a-zA-Z][a-zA-Z0-9+%.%-]*):(/.*)$")
	if not scheme or not basePath then
		return nil
	end
	local raw: string
	if string.sub(uriPart, 1, 1) == "/" then
		raw = uriPart
	else
		local dir = string.match(basePath, "^(.*/)[^/]*$") or "/"
		raw = dir .. uriPart
	end
	local segments: { string } = {}
	for part in string.gmatch(raw, "[^/]+") do
		if part == ".." then
			table.remove(segments)
		elseif part ~= "." then
			table.insert(segments, part)
		end
	end
	return `{scheme}:/{table.concat(segments, "/")}`
end

local function resolveSchemaRef(ref: string, currentDoc: SchemaNode, byId: { [string]: SchemaNode }): SchemaEntry?
	local hashAt = string.find(ref, "#", 1, true)
	local uriPart = if hashAt then string.sub(ref, 1, hashAt - 1) else ref
	local fragment = if hashAt then string.sub(ref, hashAt + 1) else ""

	local targetDoc: SchemaNode?
	if uriPart == "" then
		targetDoc = currentDoc
	else
		local baseId = if typeof(currentDoc["$id"]) == "string" then currentDoc["$id"] :: string else nil
		local resolved = resolveRefUri(baseId, uriPart)
		if not resolved then
			return nil
		end
		targetDoc = if baseId and resolved == baseId then currentDoc else byId[resolved]
	end
	if not targetDoc then
		return nil
	end
	if fragment == "" then
		return { node = targetDoc, doc = targetDoc }
	end
	if string.sub(fragment, 1, 1) ~= "/" then
		return nil
	end
	local current: unknown = targetDoc
	local rest = string.sub(fragment, 2)
	for segment in string.gmatch(rest .. "/", "([^/]*)/") do
		if typeof(current) ~= "table" then
			return nil
		end
		local unslashed = string.gsub(segment, "~1", "/")
		local key = string.gsub(unslashed, "~0", "~")
		local tbl = current :: { [any]: unknown }
		local nextVal = tbl[key]
		if nextVal == nil and string.match(key, "^%d+$") then
			nextVal = tbl[(tonumber(key) :: number) + 1]
		end
		if nextVal == nil then
			return nil
		end
		current = nextVal
	end
	if typeof(current) ~= "table" then
		return nil
	end
	return { node = current :: SchemaNode, doc = targetDoc }
end

local function expandSchemas(entries: { SchemaEntry }, byId: { [string]: SchemaNode }): { SchemaEntry }
	local out: { SchemaEntry } = {}
	local seen: { [any]: boolean } = {}
	local function visit(entry: SchemaEntry)
		if seen[entry.node] then
			return
		end
		seen[entry.node] = true
		table.insert(out, entry)
		local ref = entry.node["$ref"]
		if typeof(ref) == "string" and ref ~= "" then
			local resolved = resolveSchemaRef(ref, entry.doc, byId)
			if resolved then
				visit(resolved)
			end
		end
		local allOf = entry.node.allOf
		if typeof(allOf) == "table" then
			for _, branch in allOf :: { unknown } do
				if typeof(branch) == "table" then
					visit({ node = branch :: SchemaNode, doc = entry.doc })
				end
			end
		end
	end
	for _, entry in entries do
		visit(entry)
	end
	return out
end

type OneOfOption = {
	branch: SchemaEntry,
	tag: string,
}

local function oneOfTag(branch: SchemaNode, index: number): string
	local ref = branch["$ref"]
	if typeof(ref) == "string" then
		local def = string.match(ref, "/([^/]+)$")
		if def then
			return def
		end
	end
	return `oneOf[{index}]`
end

local function collectNodeMembers(
	entries: { SchemaEntry },
	byId: { [string]: SchemaNode }
): ({ string }, { [string]: boolean }, { [string]: { SchemaEntry } }, { SchemaEntry }, { SchemaEntry }, { OneOfOption })
	local expanded = expandSchemas(entries, byId)
	local reqSet: { [string]: boolean } = {}
	local props: { [string]: { SchemaEntry } } = {}
	local items: { SchemaEntry } = {}
	local additionalProps: { SchemaEntry } = {}
	local oneOfOptions: { OneOfOption } = {}
	for _, entry in expanded do
		if typeof(entry.node.required) == "table" then
			for _, field in entry.node.required :: { unknown } do
				if typeof(field) == "string" then
					reqSet[field] = true
				end
			end
		end
		if typeof(entry.node.properties) == "table" then
			for propName, sub in entry.node.properties :: { [string]: unknown } do
				if typeof(sub) == "table" then
					local list = props[propName]
					if not list then
						list = {}
						props[propName] = list
					end
					table.insert(list, { node = sub :: SchemaNode, doc = entry.doc })
				end
			end
		end
		if typeof(entry.node.items) == "table" then
			table.insert(items, { node = entry.node.items :: SchemaNode, doc = entry.doc })
		end
		if typeof(entry.node.additionalProperties) == "table" then
			table.insert(additionalProps, { node = entry.node.additionalProperties :: SchemaNode, doc = entry.doc })
		end
		if typeof(entry.node.oneOf) == "table" then
			for index, branch in entry.node.oneOf :: { unknown } do
				if typeof(branch) == "table" then
					local branchNode = branch :: SchemaNode
					table.insert(oneOfOptions, {
						branch = { node = branchNode, doc = entry.doc },
						tag = oneOfTag(branchNode, index),
					})
				end
			end
		end
	end
	return sortedKeys(reqSet), reqSet, props, items, additionalProps, oneOfOptions
end

local function collectRequiredPaths(
	rootEntries: { SchemaEntry },
	rootPath: string,
	byId: { [string]: SchemaNode }
): { string }
	local out: { string } = {}
	local outSet: { [string]: boolean } = {}
	local ancestors: { [any]: boolean } = {}

	local function walk(entries: { SchemaEntry }, schemaPath: string)
		local expanded = expandSchemas(entries, byId)
		local added: { any } = {}
		for _, entry in expanded do
			if not ancestors[entry.node] then
				ancestors[entry.node] = true
				table.insert(added, entry.node)
			end
		end
		if #added == 0 then
			return
		end

		local reqList, _, props, items, additionalProps, oneOfOptions = collectNodeMembers(entries, byId)
		for _, field in reqList do
			local key = `{schemaPath}.{field}`
			if not outSet[key] then
				outSet[key] = true
				table.insert(out, key)
			end
		end
		for _, propName in sortedKeys(props) do
			walk(props[propName], `{schemaPath}.{propName}`)
		end
		if #items > 0 then
			walk(items, `{schemaPath}[]`)
		end
		if #additionalProps > 0 then
			walk(additionalProps, `{schemaPath}.*`)
		end
		for _, option in oneOfOptions do
			walk({ option.branch }, `{schemaPath}|{option.tag}`)
		end

		for _, node in added do
			ancestors[node] = nil
		end
	end

	walk(rootEntries, rootPath)
	table.sort(out)
	return out
end

local function schemaForOption(option: OneOfOption): SchemaNode
	local ref = option.branch.node["$ref"]
	local docId = option.branch.doc["$id"]
	if typeof(ref) == "string" and string.sub(ref, 1, 1) == "#" and typeof(docId) == "string" then
		return { ["$ref"] = `{docId}{ref}` }
	end
	return option.branch.node
end

local function schemaFor(format: Format, loaded: { [string]: { [string]: any } }): { [string]: any }?
	local doc = loaded[format.schema]
	if not doc then
		return nil
	end
	if format.pointer then
		return { ["$ref"] = `{checker.ID_PREFIX}{format.schema}#{format.pointer}` }
	end
	return doc
end

local function checkBoth(
	format: Format,
	targetSchema: { [string]: any },
	value: unknown,
	loaded: { [string]: { [string]: any } },
	glossary: { [string]: any }
): (boolean, boolean, string, string)
	local schemaIssues, schemaErrs = checker.check(targetSchema, value, {
		root = format.name,
		glossary = glossary,
		schemas = loaded,
	})
	if #schemaErrs > 0 or schemaIssues == nil then
		return false, false, `schema error: {joined(schemaErrs)}`, "skipped"
	end
	local val, valIssues = format.validate(value, format.name)
	local schemaOk = #schemaIssues == 0
	local luauOk = val ~= nil and #valIssues == 0
	return schemaOk, luauOk, joined(schemaIssues), joined(valIssues)
end

return function(report: Report)
	-- Published-schema convention checks live in tests/guards.luau.
	local glossary, glossaryIssues = schema.load.glossary("schemas")
	local loaded, loadIssues = schema.load.schemas("schemas")
	if not glossary or not loaded then
		report(
			false,
			"published schemas under schemas/ loaded for agreement checks",
			`glossary: {joined(glossaryIssues)}; schemas: {joined(loadIssues)}`
		)
		return
	end
	local byId = indexById(loaded)

	for _, format in FORMATS do
		local doc = loaded[format.schema]
		local targetSchema = schemaFor(format, loaded)
		report(
			doc ~= nil and targetSchema ~= nil and doc.layer == "socket" and doc["$id"] == `{checker.ID_PREFIX}{format.schema}`,
			`{format.name}: schemas/{format.schema} is published at layer socket`,
			if doc then `{doc["$id"]}@{doc.version} (layer {doc.layer})` else "missing"
		)
		if not targetSchema then
			continue
		end

		local singleFileGaps: { [string]: string } = {}
		for _, rule in format.luauOnly do
			if rule.singleFileGap and rule.file then
				singleFileGaps[rule.file] = rule.name
			end
		end

		-- 1. Repository files, invalid fixtures, and synthetic edge cases.
		local files = format.files()
		local mismatches: { string } = {}
		local accepted, refused, skipped = 0, 0, 0
		for _, file in files do
			if singleFileGaps[file] then
				skipped += 1
				continue
			end
			local decoded = runtime.jsonDecode(runtime.readFile(file))
			local schemaOk, luauOk, schemaDetail, luauDetail = checkBoth(format, targetSchema, decoded, loaded, glossary)
			if schemaOk ~= luauOk then
				table.insert(mismatches, `{file}: schema={schemaOk} ({schemaDetail}) vs luau={luauOk} ({luauDetail})`)
			elseif schemaOk then
				accepted += 1
			else
				refused += 1
			end
		end

		local extraCases = if format.cases then format.cases() else {}
		local edgeAccepted, edgeRefused = 0, 0
		for _, entry in extraCases do
			local schemaOk, luauOk, schemaDetail, luauDetail = checkBoth(format, targetSchema, entry.value, loaded, glossary)
			if schemaOk ~= luauOk then
				table.insert(mismatches, `{entry.label}: schema={schemaOk} ({schemaDetail}) vs luau={luauOk} ({luauDetail})`)
			elseif schemaOk then
				edgeAccepted += 1
			else
				edgeRefused += 1
			end
		end

		report(
			#files > 0 and #mismatches == 0,
			`{format.name}: schema and Luau validator agree on every repository file, invalid fixture, and edge case`,
			if #mismatches == 0
				then `{#files - skipped} file(s) ({accepted} accepted, {refused} refused, {skipped} Luau-only) and {#extraCases} case(s) ({edgeAccepted} accepted, {edgeRefused} refused)`
				else joined(mismatches)
		)

		-- 2. Declared Luau-only rules: schema accepts and Luau refuses each witness.
		for _, rule in format.luauOnly do
			local value: unknown = rule.value
			if value == nil and rule.file then
				value = runtime.jsonDecode(runtime.readFile(rule.file))
			end
			local schemaIssues, schemaErrs = checker.check(targetSchema, value, {
				root = format.name,
				glossary = glossary,
				schemas = loaded,
			})
			local schemaAccepts = #schemaErrs == 0 and schemaIssues ~= nil and #schemaIssues == 0
			local luauRefuses: boolean
			local luauDetail: string
			if rule.luauRefuses then
				luauRefuses, luauDetail = rule.luauRefuses()
			else
				local val, valIssues = format.validate(value, format.name)
				luauRefuses = val == nil and #valIssues > 0
				luauDetail = joined(valIssues)
			end
			report(
				schemaAccepts and luauRefuses,
				`{format.name}: Luau-only rule "{rule.name}" is accepted by schema and refused by Luau`,
				`schema={if schemaAccepts then "accept" else joined(schemaIssues)}; luau={if luauRefuses then "refuse" else "accept"} ({luauDetail})`
			)
		end

		-- 3. Every-field fixture(s): both validator and schema accept; an extra field fails.
		local everyFailures: { string } = {}
		for _, fixture in format.everyFields do
			local schemaOk, luauOk, schemaDetail, luauDetail = checkBoth(format, targetSchema, fixture.value, loaded, glossary)
			if not schemaOk or not luauOk then
				table.insert(everyFailures, `{fixture.label}: schema={schemaOk} ({schemaDetail}), luau={luauOk} ({luauDetail})`)
			else
				local withExtra = table.clone(fixture.value :: { [string]: unknown })
				withExtra._undeclared_field = "drift"
				local extraSchemaOk, extraLuauOk, extraSchemaDetail, extraLuauDetail = checkBoth(format, targetSchema, withExtra, loaded, glossary)
				if extraSchemaOk or extraLuauOk then
					table.insert(everyFailures, `{fixture.label}+extra: schema={extraSchemaOk} ({extraSchemaDetail}), luau={extraLuauOk} ({extraLuauDetail})`)
				end
			end
		end
		report(
			#format.everyFields > 0 and #everyFailures == 0,
			`{format.name}: every-field fixture passes both validator and schema, and an added undeclared field fails both`,
			if #everyFailures == 0 then `{#format.everyFields} every-field fixture(s) verified` else joined(everyFailures)
		)

		-- 4. Derived required-field omissions at every schema level, plus optional-property agreement.
		local rootEntries: { SchemaEntry } = { { node = targetSchema, doc = doc } }
		local expectedRequired = collectRequiredPaths(rootEntries, format.name, byId)
		local coveredRequired: { [string]: boolean } = {}
		local requiredFailures: { string } = {}
		local requiredCases, optionalCases = 0, 0

		for _, fixture in format.everyFields do
			local function walkFixture(
				entries: { SchemaEntry },
				currentValue: unknown,
				valuePath: { PathStep },
				schemaPath: string
			)
				if typeof(currentValue) ~= "table" then
					return
				end
				local reqList, reqSet, props, items, additionalProps, oneOfOptions = collectNodeMembers(entries, byId)
				local tbl = currentValue :: { [any]: unknown }

				if tbl[1] ~= nil then
					if #items > 0 then
						for index = 1, #tbl do
							local nextPath = table.clone(valuePath)
							table.insert(nextPath, index)
							walkFixture(items, tbl[index], nextPath, `{schemaPath}[]`)
						end
					end
					return
				end

				for _, field in reqList do
					local reqKey = `{schemaPath}.{field}`
					coveredRequired[reqKey] = true
					requiredCases += 1
					local fieldPath = formatPath(format.name, valuePath, field)
					if tbl[field] == nil then
						table.insert(
							requiredFailures,
							`{fixture.label}: {fieldPath} is required by schema but absent from fixture`
						)
					else
						local mutated = withoutField(fixture.value, valuePath, field)
						local schemaOk, luauOk, schemaDetail, luauDetail =
							checkBoth(format, targetSchema, mutated, loaded, glossary)
						if schemaOk or luauOk then
							table.insert(
								requiredFailures,
								`{fixture.label} without required {fieldPath}: schema={if schemaOk then "accept" else "refuse"} ({schemaDetail}) vs luau={if luauOk then "accept" else "refuse"} ({luauDetail})`
							)
						end
					end
				end

				for _, propName in sortedKeys(props) do
					if not reqSet[propName] and tbl[propName] ~= nil then
						optionalCases += 1
						local fieldPath = formatPath(format.name, valuePath, propName)
						local mutated = withoutField(fixture.value, valuePath, propName)
						local schemaOk, luauOk, schemaDetail, luauDetail =
							checkBoth(format, targetSchema, mutated, loaded, glossary)
						local omissions = fixture.luauOnlyOmissions
						local expectedGap = if omissions then omissions[fieldPath] else nil
						if expectedGap then
							if not schemaOk or luauOk then
								table.insert(
									requiredFailures,
									`{fixture.label} without optional {fieldPath} (expected Luau-only "{expectedGap}"): schema={if schemaOk then "accept" else "refuse"} ({schemaDetail}) vs luau={if luauOk then "accept" else "refuse"} ({luauDetail})`
								)
							end
						elseif schemaOk ~= luauOk then
							table.insert(
								requiredFailures,
								`{fixture.label} without optional {fieldPath}: schema={if schemaOk then "accept" else "refuse"} ({schemaDetail}) vs luau={if luauOk then "accept" else "refuse"} ({luauDetail})`
							)
						end
					end
				end

				for _, propName in sortedKeys(props) do
					if tbl[propName] ~= nil then
						local nextPath = table.clone(valuePath)
						table.insert(nextPath, propName)
						walkFixture(props[propName], tbl[propName], nextPath, `{schemaPath}.{propName}`)
					end
				end

				if #additionalProps > 0 then
					for _, key in sortedKeys(tbl :: { [string]: any }) do
						if props[key] == nil then
							local nextPath = table.clone(valuePath)
							table.insert(nextPath, key)
							walkFixture(additionalProps, tbl[key], nextPath, `{schemaPath}.*`)
						end
					end
				end

				for _, option in oneOfOptions do
					local branchIssues, branchErrs = checker.check(schemaForOption(option), currentValue, {
						root = format.name,
						glossary = glossary,
						schemas = loaded,
					})
					if #branchErrs == 0 and branchIssues ~= nil and #branchIssues == 0 then
						walkFixture({ option.branch }, currentValue, valuePath, `{schemaPath}|{option.tag}`)
					end
				end
			end

			walkFixture(rootEntries, fixture.value, {}, format.name)
		end

		for _, reqKey in expectedRequired do
			if not coveredRequired[reqKey] then
				table.insert(
					requiredFailures,
					`uncovered required field {reqKey}: no every-field fixture reaches it`
				)
			end
		end

		report(
			#expectedRequired > 0 and #requiredFailures == 0,
			`{format.name}: removing any required field is refused by both schema and Luau, and removing any optional property gets the same verdict`,
			if #requiredFailures == 0
				then `{#expectedRequired} required field(s) covered across {requiredCases} omission case(s), plus {optionalCases} optional omission case(s)`
				else joined(requiredFailures)
		)
	end
end
