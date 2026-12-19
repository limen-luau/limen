--!strict
-- Witness for schemas/sockets/check.json: converts every workflow gate node in
-- workflows/, every oracle gate in targets/, every Done when command in briefs
-- under tests/fixtures/, and the base commit policy into check values, checks
-- each against the published socket and its kind's exact fields, confirms all
-- four kinds appear, and verifies undeclared fields are refused.

local brief = require("@brief")
local checks = require("@checks")
local record = require("@planning/record")
local runtime = require("@runtime")
local schema = require("@schema")
local workflowTypes = require("@workflow/types")

type Report = (ok: boolean, label: string, detail: string) -> ()

local checker = schema.checker

local function joined(lines: { string }?): string
	if not lines or #lines == 0 then
		return "none"
	end
	return table.concat(lines, "; ")
end

local function contains(lines: { string }?, needle: string): boolean
	if not lines then
		return false
	end
	for _, line in lines do
		if string.find(line, needle, 1, true) then
			return true
		end
	end
	return false
end

local function sortedJsonFiles(dir: string): { string }
	local out: { string } = {}
	for _, name in runtime.listDir(dir) do
		if string.match(name, "%.json$") then
			table.insert(out, `{dir}/{name}`)
		end
	end
	table.sort(out)
	return out
end

local function walkMarkdown(dir: string, out: { string })
	local names = runtime.listDir(dir)
	table.sort(names)
	for _, name in names do
		local path = `{dir}/{name}`
		if runtime.isDir(path) then
			walkMarkdown(path, out)
		elseif string.match(name, "%.md$") then
			table.insert(out, path)
		end
	end
end

-- Verifies a converted run carries exactly the fields its kind needs.
local function exactRunFields(run: checks.Run): string?
	if run.kind == "builtin" then
		if typeof(run.name) ~= "string" or run.name == "" then
			return "builtin run missing name"
		end
		if run.argv ~= nil or run.cwd ~= nil or run.command ~= nil then
			return "builtin run carries non-builtin fields"
		end
		if run.params ~= nil and next(run.params :: { [string]: unknown }) == nil then
			return "builtin run carries empty params"
		end
		return nil
	elseif run.kind == "argv" then
		if typeof(run.argv) ~= "table" or #(run.argv :: { string }) == 0 or typeof(run.cwd) ~= "string" then
			return "argv run missing argv or cwd"
		end
		if run.name ~= nil or run.params ~= nil or run.command ~= nil then
			return "argv run carries non-argv fields"
		end
		return nil
	elseif run.kind == "shell" then
		if typeof(run.command) ~= "string" or run.command == "" then
			return "shell run missing command"
		end
		if run.name ~= nil or run.params ~= nil or run.argv ~= nil or run.cwd ~= nil then
			return "shell run carries non-shell fields"
		end
		return nil
	end
	return `unknown run kind "{tostring(run.kind)}"`
end

return function(report: Report)
	local glossary, glossaryIssues = schema.load.glossary("schemas")
	local loadedSchemas, schemaIssues = schema.load.schemas("schemas")
	local checkSocket = if loadedSchemas then loadedSchemas["sockets/check.json"] else nil
	report(
		glossary ~= nil
			and checkSocket ~= nil
			and checkSocket["$schema"] == checker.DRAFT
			and checkSocket["$id"] == "schema:/sockets/check.json"
			and checkSocket.version == "0.1.0"
			and checkSocket.layer == "socket",
		"schemas/sockets/check.json validates as a published socket against schemas/glossary.json",
		if checkSocket
			then `{checkSocket["$id"]}@{checkSocket.version} (layer {checkSocket.layer})`
			else `glossary: {joined(glossaryIssues)}; schemas: {joined(schemaIssues)}`
	)
	if not glossary or not checkSocket then
		return
	end

	local seenRunKinds: { [string]: number } = {}
	local seenJudges: { [string]: number } = {}

	local function verifyCheck(label: string, value: checks.Check, failures: { string })
		local issues, errs = checker.check(checkSocket, value, { root = "check", glossary = glossary })
		if #errs > 0 then
			table.insert(failures, `{label}: schema error: {joined(errs)}`)
			return
		end
		if not issues or #issues > 0 then
			table.insert(failures, `{label}: {joined(issues)}`)
			return
		end
		local shapeErr = exactRunFields(value.run)
		if shapeErr then
			table.insert(failures, `{label}: {shapeErr}`)
			return
		end
		seenRunKinds[value.run.kind] = (seenRunKinds[value.run.kind] or 0) + 1
		seenJudges[value.judge] = (seenJudges[value.judge] or 0) + 1
	end

	-- 1. Every gate node in workflows/.
	local gateFailures: { string } = {}
	local gateChecks: { checks.Check } = {}
	local gateRoleParams = 0
	for _, file in sortedJsonFiles("workflows") do
		local wf = runtime.jsonDecode(runtime.readFile(file)) :: workflowTypes.Workflow
		for _, node in wf.nodes do
			if node.kind == "gate" then
				local converted = checks.fromGateNode(node)
				table.insert(gateChecks, converted)
				verifyCheck(`{file}#{node.id}`, converted, gateFailures)
				local claimKey = if typeof(node.run) == "string" then node.run else node.id
				local expectedClaim = record.CLAIMS[claimKey]
				if expectedClaim and converted.claim ~= expectedClaim then
					table.insert(gateFailures, `{file}#{node.id}: claim drifted from record.CLAIMS`)
				end
				if converted.run.kind == "builtin" then
					if node.role then
						if converted.run.params == nil or converted.run.params.role ~= node.role then
							table.insert(gateFailures, `{file}#{node.id}: role parameter not preserved`)
						else
							gateRoleParams += 1
						end
					elseif converted.run.params ~= nil then
						table.insert(gateFailures, `{file}#{node.id}: unexpected params without node.role`)
					end
				end
			end
		end
	end
	report(
		#gateChecks > 0 and #gateFailures == 0 and gateRoleParams > 0 and record.CLAIMS == checks.BUILTIN_CLAIMS,
		"every gate node in workflows/ converts and validates against the check socket, sharing one claims table with record",
		if #gateFailures == 0 and record.CLAIMS == checks.BUILTIN_CLAIMS
			then `{#gateChecks} gate node(s) validated ({gateRoleParams} with role param)`
			elseif record.CLAIMS ~= checks.BUILTIN_CLAIMS then "record.CLAIMS and checks.BUILTIN_CLAIMS are distinct tables"
			else joined(gateFailures)
	)

	-- 2. Every oracle gate in targets/.
	local oracleFailures: { string } = {}
	local oracleChecks: { checks.Check } = {}
	local oracleWithPaths = 0
	for _, file in sortedJsonFiles("targets") do
		local target, loadIssues = schema.load.target(file)
		if not target then
			table.insert(oracleFailures, `{file}: {joined(loadIssues)}`)
		elseif target.oracles then
			for _, gate in target.oracles.gates do
				local converted = checks.fromOracleGate(gate)
				table.insert(oracleChecks, converted)
				verifyCheck(`{file}#{gate.id}`, converted, oracleFailures)
				if converted.run.argv == nil or #converted.run.argv ~= #gate.run then
					table.insert(oracleFailures, `{file}#{gate.id}: argv was not preserved verbatim`)
				end
				if gate.paths and #gate.paths > 0 then
					if converted.paths == nil or #converted.paths ~= #gate.paths then
						table.insert(oracleFailures, `{file}#{gate.id}: paths filter not preserved`)
					else
						oracleWithPaths += 1
					end
				elseif converted.paths ~= nil then
					table.insert(oracleFailures, `{file}#{gate.id}: unexpected paths filter`)
				end
			end
		end
	end
	report(
		#oracleChecks > 0 and #oracleFailures == 0 and oracleWithPaths > 0,
		"every oracle gate in targets/ converts and validates against the check socket",
		if #oracleFailures == 0
			then `{#oracleChecks} oracle gate(s) validated ({oracleWithPaths} with paths filter)`
			else joined(oracleFailures)
	)

	-- 3. Every Done when command in briefs under tests/fixtures/, plus a no-worse witness.
	local briefFailures: { string } = {}
	local briefChecks: { checks.Check } = {}
	local briefFiles = 0
	local markdownFiles: { string } = {}
	walkMarkdown("tests/fixtures", markdownFiles)
	for _, file in markdownFiles do
		local parsed = brief.parse(runtime.readFile(file))
		if parsed then
			briefFiles += 1
			local converted = checks.fromBrief(parsed)
			if #converted ~= #parsed.commands then
				table.insert(briefFailures, `{file}: converted {#converted} of {#parsed.commands} commands`)
			end
			for index, item in converted do
				table.insert(briefChecks, item)
				verifyCheck(`{file}#done-when-{index}`, item, briefFailures)
				if item.run.command ~= parsed.commands[index] then
					table.insert(briefFailures, `{file}#done-when-{index}: shell command string was altered`)
				end
			end
		end
	end
	local noWorseCheck = checks.fromDoneWhen("grep -c finding src/findings.txt", "no-worse", 3)
	verifyCheck("witness#no-worse", noWorseCheck, briefFailures)
	report(
		briefFiles > 0 and #briefChecks > 0 and #briefFailures == 0 and noWorseCheck.judge == "no-worse",
		"every Done when command in briefs under tests/fixtures/ (and a no-worse command) validates against the check socket",
		if #briefFailures == 0
			then `{#briefChecks} command(s) from {briefFiles} fixture brief(s) plus 1 no-worse witness validated`
			else joined(briefFailures)
	)

	-- 4. Base commit policy as the commit-rules built-in parameterized by file path.
	local policyPath = "packs/base/policies/commits.json"
	local rawPolicy = runtime.jsonDecode(runtime.readFile(policyPath))
	local policy, policyIssues = schema.validate.policy(rawPolicy)
	local policyFailures: { string } = {}
	local policyCheck: checks.Check? = nil
	if not policy then
		table.insert(policyFailures, `{policyPath}: {joined(policyIssues)}`)
	else
		local converted = checks.fromCommitPolicy(policy, policyPath)
		policyCheck = converted
		verifyCheck(policyPath, converted, policyFailures)
		if converted.run.name ~= "commit-rules" or not converted.run.params or converted.run.params.policy ~= policyPath then
			table.insert(policyFailures, `{policyPath}: must run commit-rules parameterized by {policyPath}`)
		end
	end
	report(
		policyCheck ~= nil and #policyFailures == 0,
		"packs/base/policies/commits.json converts to the commit-rules built-in referencing the policy file and validates",
		if #policyFailures == 0 and policyCheck
			then `id={policyCheck.id}, run={policyCheck.run.kind}:{policyCheck.run.name}, policy={policyPath}`
			else joined(policyFailures)
	)

	-- 5. All four declaration kinds, all three run kinds, and all three judgements appeared at least once.
	local allPresent = #gateChecks >= 1
		and #oracleChecks >= 1
		and #briefChecks >= 1
		and policyCheck ~= nil
		and (seenRunKinds.builtin or 0) >= 1
		and (seenRunKinds.argv or 0) >= 1
		and (seenRunKinds.shell or 0) >= 1
		and (seenJudges["exit-zero"] or 0) >= 1
		and (seenJudges["fail-to-pass"] or 0) >= 1
		and (seenJudges["no-worse"] or 0) >= 1
	report(
		allPresent,
		"each of the four check kinds, three run forms, and three judgements appears at least once",
		`gates={#gateChecks}, oracles={#oracleChecks}, brief={#briefChecks}, policy={if policyCheck then 1 else 0}; builtin={seenRunKinds.builtin or 0}, argv={seenRunKinds.argv or 0}, shell={seenRunKinds.shell or 0}`
	)

	-- 6. A converted value given one undeclared field is refused at root, run, and run.params.
	if policyCheck then
		local withRootExtra = table.clone(policyCheck :: any)
		withRootExtra.extra = "undeclared"
		local rootIssues, rootErrs = checker.check(checkSocket, withRootExtra, { root = "check", glossary = glossary })

		local withRunExtra = table.clone(policyCheck :: any)
		withRunExtra.run = table.clone(policyCheck.run :: any)
		withRunExtra.run.extra = true
		local runIssues, runErrs = checker.check(checkSocket, withRunExtra, { root = "check", glossary = glossary })

		local withParamsExtra = table.clone(policyCheck :: any)
		withParamsExtra.run = table.clone(policyCheck.run :: any)
		withParamsExtra.run.params = table.clone((policyCheck.run.params :: any) :: { [string]: unknown })
		withParamsExtra.run.params.extra = "undeclared"
		local paramsIssues, paramsErrs = checker.check(checkSocket, withParamsExtra, { root = "check", glossary = glossary })

		report(
			#rootErrs == 0
				and contains(rootIssues, "check.extra: is not allowed")
				and #runErrs == 0
				and contains(runIssues, "check.run.extra: is not allowed")
				and #paramsErrs == 0
				and contains(paramsIssues, "check.run.params.extra: is not allowed"),
			"a converted check given an undeclared field at root, run, or run.params is refused",
			`root: {joined(rootIssues)}; run: {joined(runIssues)}; params: {joined(paramsIssues)}`
		)
	end
end
