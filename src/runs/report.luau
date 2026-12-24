--!strict
-- `limen runs report`: reads every `record.json` under the runs folders and
-- aggregates per (role, launcher, model) performance, cost, turns, duration,
-- gate failures, and missing-field counts. Defensive against older layouts:
-- never fails on an old or incomplete record.

local runtime = require("@runtime")
local schema = require("@schema")

local report = {}

export type Filters = {
	target: string?,
	since: string?,
}

export type Row = schema.RunsReportRow
export type MissingField = schema.RunsReportMissingField
export type Data = schema.RunsReport

local function trim(text: string): string
	return (string.match(text, "^%s*(.-)%s*$")) or ""
end

local function finiteNonNegative(value: unknown): number?
	if typeof(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge or value < 0 then
		return nil
	end
	return value
end

-- Parses a dollar spent amount (such as "$0.1092", "$1,234.50", or a number)
-- in one place. Returns nil when absent, unparseable, or marked unreported.
function report.parseSpent(value: unknown): number?
	local numeric = finiteNonNegative(value)
	if numeric ~= nil then
		return numeric
	end
	if typeof(value) ~= "string" then
		return nil
	end
	local cleaned = trim(value)
	local lower = string.lower(cleaned)
	if cleaned == "" or lower == "not reported" or lower == "unknown" or lower == "-" then
		return nil
	end
	local body = string.match(cleaned, "^%$?%s*([%d,]+%.?%d*)$")
	if not body then
		body = string.match(cleaned, "^%$?%s*(%.%d+)$")
	end
	if not body then
		return nil
	end
	local digits = (string.gsub(body, ",", ""))
	return finiteNonNegative(tonumber(digits))
end

-- Parses a turn count (integer string or non-negative number).
function report.parseTurns(value: unknown): number?
	local numeric = finiteNonNegative(value)
	if numeric ~= nil then
		return numeric
	end
	if typeof(value) ~= "string" then
		return nil
	end
	local cleaned = trim(value)
	if not string.match(cleaned, "^%d+$") then
		return nil
	end
	return finiteNonNegative(tonumber(cleaned))
end

-- Normalizes a model name: client defaults are reported as "default", never
-- guessed from reportedModels. Returns `(model, wasMissing)`.
function report.normalizeModel(value: unknown): (string, boolean)
	if typeof(value) ~= "string" then
		return "default", true
	end
	local cleaned = trim(value)
	if cleaned == "" then
		return "default", true
	end
	local lower = string.lower(cleaned)
	if lower == "client default" or lower == "default" then
		return "default", false
	end
	return cleaned, false
end

-- Validates and normalizes a YYYY-MM-DD date or ISO 8601 timestamp prefix.
function report.normalizeDate(value: unknown): string?
	if typeof(value) ~= "string" then
		return nil
	end
	local cleaned = trim(value)
	local year, month, day = string.match(cleaned, "^(%d%d%d%d)%-(%d%d)%-(%d%d)")
	if not year or not month or not day then
		return nil
	end
	local m = tonumber(month) :: number
	local d = tonumber(day) :: number
	if m < 1 or m > 12 or d < 1 or d > 31 then
		return nil
	end
	local time = string.match(cleaned, "^%d%d%d%d%-%d%d%-%d%d[T ](%d%d:%d%d:%d%d)")
	if time then
		return `{year}-{month}-{day}T{time}`
	end
	return `{year}-{month}-{day}`
end

local function dateAtOrAfter(recordDate: string, sinceDate: string): boolean
	if #recordDate > 10 and #sinceDate > 10 then
		return recordDate >= sinceDate
	end
	return string.sub(recordDate, 1, 10) >= string.sub(sinceDate, 1, 10)
end

local function nonEmptyString(value: unknown): string?
	if typeof(value) ~= "string" then
		return nil
	end
	local cleaned = trim(value)
	if cleaned == "" then
		return nil
	end
	return cleaned
end

local function isObjectTable(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local tbl = value :: { [unknown]: unknown }
	return not (next(tbl) ~= nil and tbl[1] ~= nil)
end

local function isArrayTable(value: unknown): boolean
	if typeof(value) ~= "table" then
		return false
	end
	local tbl = value :: { [unknown]: unknown }
	if next(tbl) == nil then
		return true
	end
	local count = 0
	for k in tbl do
		if typeof(k) ~= "number" or k < 1 or k % 1 ~= 0 then
			return false
		end
		count += 1
	end
	return count == #tbl
end

local function rowKeyOf(role: string, launcher: string, model: string): string
	return `{role}\0{launcher}\0{model}`
end

local function sumNumericField(entries: { { [string]: any } }, field: string): number?
	if #entries == 0 then
		return nil
	end
	local total = 0
	for _, entry in entries do
		local val = finiteNonNegative(entry[field])
		if val == nil then
			return nil
		end
		total += val
	end
	return total
end

local function recordTarget(rec: { [string]: any }): string?
	if typeof(rec.brief) == "table" then
		local t = nonEmptyString((rec.brief :: { [string]: any }).target)
		if t then
			return t
		end
	end
	if typeof(rec.run) == "table" then
		return nonEmptyString((rec.run :: { [string]: any }).target)
	end
	return nil
end

local function recordDateOf(rec: { [string]: any }): string?
	if typeof(rec.run) == "table" then
		local run = rec.run :: { [string]: any }
		local started = report.normalizeDate(run.started)
		if started then
			return started
		end
		local closed = report.normalizeDate(run.closed)
		if closed then
			return closed
		end
	end
	return nil
end

type Accumulator = {
	role: string,
	launcher: string,
	model: string,
	runs: number,
	accepted: number,
	firstAttemptPasses: number,
	passedCount: number,
	attemptsSum: number,
	gateFailures: { [string]: number },
	totalCost: number,
	costCount: number,
	totalTurns: number,
	turnsCount: number,
	totalImplementMinutes: number,
	implementMinutesCount: number,
}

-- Collects every `record.json` across `runDirs`, deduplicated by run id (or
-- directory name when the record omits `run.id`).
function report.collect(runDirs: { string }, filters: Filters?): Data
	local targetFilter = if filters then nonEmptyString(filters.target) else nil
	local sinceFilter = if filters and filters.since then report.normalizeDate(filters.since) else nil

	local groups: { [string]: Accumulator } = {}
	local missingRecords: { [string]: number } = {}
	local missingRows: { [string]: { [string]: boolean } } = {}
	local seenRuns: { [string]: boolean } = {}
	local matchedRecords = 0
	local unreadable = 0

	for _, runsDir in runDirs do
		if not runtime.isDir(runsDir) then
			continue
		end
		local names = runtime.listDir(runsDir)
		table.sort(names)
		for _, name in names do
			local file = `{runsDir}/{name}/record.json`
			if not runtime.isFile(file) then
				continue
			end
			local okRead, raw = pcall(runtime.readFile, file)
			if not okRead then
				unreadable += 1
				continue
			end
			local okDecode, decoded = pcall(runtime.jsonDecode, raw)
			if not okDecode or not isObjectTable(decoded) then
				unreadable += 1
				continue
			end
			local rec = decoded :: { [string]: any }
			local runObj = if typeof(rec.run) == "table" then rec.run :: { [string]: any } else nil
			local runId = (runObj and nonEmptyString(runObj.id)) or name
			if seenRuns[runId] then
				continue
			end
			seenRuns[runId] = true

			local target = recordTarget(rec)
			if targetFilter and target ~= targetFilter then
				continue
			end
			local recDate = recordDateOf(rec)
			if sinceFilter and (not recDate or not dateAtOrAfter(recDate, sinceFilter)) then
				continue
			end

			matchedRecords += 1
			local missing: { string } = {}
			local function markMissing(field: string)
				table.insert(missing, field)
			end

			local briefObj = if typeof(rec.brief) == "table" then rec.brief :: { [string]: any } else nil
			local role = if briefObj then nonEmptyString(briefObj.role) else nil
			if not role then
				role = "unknown"
				markMissing("brief.role")
			end
			if not target then
				markMissing("brief.target")
			end
			if not runObj or not nonEmptyString(runObj.harness) then
				markMissing("run.harness")
			end
			if not runObj or not report.normalizeDate(runObj.started) then
				markMissing("run.started")
			end
			if not runObj or not report.normalizeDate(runObj.closed) then
				markMissing("run.closed")
			end

			local outcomeObj = if typeof(rec.outcome) == "table" then rec.outcome :: { [string]: any } else nil
			if not outcomeObj then
				markMissing("outcome")
			end

			local launcher = "unknown"
			local model = "default"
			local selectedClients: { { [string]: any } } = {}
			local runCost: number? = nil
			local runTurns: number? = nil

			if isArrayTable(rec.clients) and #(rec.clients :: { any }) > 0 then
				local allClients: { { [string]: any } } = {}
				local implClients: { { [string]: any } } = {}
				for _, item in rec.clients :: { any } do
					if typeof(item) == "table" then
						local client = item :: { [string]: any }
						table.insert(allClients, client)
						if client.node == "implement" then
							table.insert(implClients, client)
						end
					end
				end
				selectedClients = if #implClients > 0 then implClients else allClients
				if #selectedClients > 0 then
					local chosen = selectedClients[#selectedClients]
					local chosenLauncher = nonEmptyString(chosen.launcher)
					if chosenLauncher then
						launcher = chosenLauncher
					else
						markMissing("clients.launcher")
					end
					local chosenModel, modelMissing = report.normalizeModel(chosen.model)
					model = chosenModel
					if modelMissing then
						markMissing("clients.model")
					end

					local costSum = 0
					local costOk = true
					local turnsSum = 0
					local turnsOk = true
					for _, client in selectedClients do
						local parsedSpent = report.parseSpent(if client.spent ~= nil then client.spent else client.cost)
						if parsedSpent == nil then
							costOk = false
						else
							costSum += parsedSpent
						end
						local parsedTurns = report.parseTurns(client.turns)
						if parsedTurns == nil then
							turnsOk = false
						else
							turnsSum += parsedTurns
						end
					end
					if costOk then
						runCost = costSum
					else
						markMissing("clients.spent")
					end
					if turnsOk then
						runTurns = turnsSum
					else
						markMissing("clients.turns")
					end
				else
					markMissing("clients")
				end
			else
				markMissing("clients")
				if outcomeObj then
					runCost = report.parseSpent(if outcomeObj.cost ~= nil then outcomeObj.cost else outcomeObj.costText)
				end
			end

			local accepted = false
			if isArrayTable(rec.answers) then
				local lastReview: { [string]: any }? = nil
				for _, item in rec.answers :: { any } do
					if typeof(item) == "table" and (item :: { [string]: any }).node == "review" then
						lastReview = item :: { [string]: any }
					end
				end
				if lastReview and typeof(lastReview.option) == "string" then
					local opt = trim(lastReview.option)
					accepted = opt == "accept" or string.match(opt, "^accept%s") ~= nil
				end
			else
				markMissing("answers")
			end

			local firstAttemptPass = false
			local attemptsToPass: number? = nil
			local implementSeconds: number? = nil
			local implNodes: { { [string]: any } } = {}
			if isArrayTable(rec.nodes) then
				for _, item in rec.nodes :: { any } do
					if typeof(item) == "table" then
						local node = item :: { [string]: any }
						if node.id == "implement" and node.asCheck ~= true then
							table.insert(implNodes, node)
						end
					end
				end
				if #implNodes > 0 then
					local firstVisit = implNodes[1]
					local firstAttempts = if typeof(firstVisit.attempts) == "number" and firstVisit.attempts >= 1
						then firstVisit.attempts
						else 1
					firstAttemptPass = firstVisit.status == "passed" and firstAttempts == 1
					local lastPass: { [string]: any }? = nil
					for _, node in implNodes do
						if node.status == "passed" then
							lastPass = node
						end
					end
					if lastPass then
						attemptsToPass = if typeof(lastPass.attempts) == "number" and lastPass.attempts >= 1
							then lastPass.attempts
							else 1
					end
					implementSeconds = sumNumericField(implNodes, "seconds")
				else
					markMissing("nodes.implement")
				end
			else
				markMissing("nodes")
			end
			if implementSeconds == nil then
				implementSeconds = sumNumericField(selectedClients, "seconds")
			end
			if implementSeconds == nil then
				markMissing("implement.seconds")
			end

			local key = rowKeyOf(role :: string, launcher, model)
			local acc = groups[key]
			if not acc then
				acc = {
					role = role :: string,
					launcher = launcher,
					model = model,
					runs = 0,
					accepted = 0,
					firstAttemptPasses = 0,
					passedCount = 0,
					attemptsSum = 0,
					gateFailures = {},
					totalCost = 0,
					costCount = 0,
					totalTurns = 0,
					turnsCount = 0,
					totalImplementMinutes = 0,
					implementMinutesCount = 0,
				}
				groups[key] = acc
			end

			acc.runs += 1
			if accepted then
				acc.accepted += 1
			end
			if firstAttemptPass then
				acc.firstAttemptPasses += 1
			end
			if attemptsToPass ~= nil then
				acc.passedCount += 1
				acc.attemptsSum += attemptsToPass
			end
			if runCost ~= nil then
				acc.totalCost += runCost
				acc.costCount += 1
			end
			if runTurns ~= nil then
				acc.totalTurns += runTurns
				acc.turnsCount += 1
			end
			if implementSeconds ~= nil then
				acc.totalImplementMinutes += implementSeconds / 60
				acc.implementMinutesCount += 1
			end

			if isArrayTable(rec.gates) then
				for _, item in rec.gates :: { any } do
					if typeof(item) == "table" then
						local gate = item :: { [string]: any }
						if gate.ok == false then
							local checkName = nonEmptyString(gate.id) or nonEmptyString(gate.gate) or "unknown"
							acc.gateFailures[checkName] = (acc.gateFailures[checkName] or 0) + 1
						end
					end
				end
			else
				markMissing("gates")
				if isArrayTable(rec.nodes) then
					for _, item in rec.nodes :: { any } do
						if typeof(item) == "table" then
							local node = item :: { [string]: any }
							if node.kind == "gate" and node.status == "failed" then
								local checkName = nonEmptyString(node.id)
								if checkName then
									acc.gateFailures[checkName] = (acc.gateFailures[checkName] or 0) + 1
								end
							end
						end
					end
				end
			end

			local recordedField: { [string]: boolean } = {}
			for _, field in missing do
				if not recordedField[field] then
					recordedField[field] = true
					missingRecords[field] = (missingRecords[field] or 0) + 1
					if not missingRows[field] then
						missingRows[field] = {}
					end
					missingRows[field][key] = true
				end
			end
		end
	end

	local rows: { Row } = {}
	for _, acc in groups do
		local row: Row = {
			role = acc.role,
			launcher = acc.launcher,
			model = acc.model,
			runs = acc.runs,
			accepted = acc.accepted,
			firstAttemptPasses = acc.firstAttemptPasses,
			passedCount = acc.passedCount,
			meanAttemptsToPass = if acc.passedCount > 0 then acc.attemptsSum / acc.passedCount else nil,
			gateFailures = acc.gateFailures,
			totalCost = if acc.costCount > 0 then acc.totalCost else nil,
			meanCost = if acc.costCount > 0 then acc.totalCost / acc.costCount else nil,
			costCount = acc.costCount,
			meanTurns = if acc.turnsCount > 0 then acc.totalTurns / acc.turnsCount else nil,
			turnsCount = acc.turnsCount,
			meanImplementMinutes = if acc.implementMinutesCount > 0
				then acc.totalImplementMinutes / acc.implementMinutesCount
				else nil,
			implementMinutesCount = acc.implementMinutesCount,
		}
		table.insert(rows, row)
	end
	table.sort(rows, function(a: Row, b: Row): boolean
		if a.role ~= b.role then
			return a.role < b.role
		end
		if a.launcher ~= b.launcher then
			return a.launcher < b.launcher
		end
		return a.model < b.model
	end)

	local fieldNames: { string } = {}
	for field in missingRecords do
		table.insert(fieldNames, field)
	end
	table.sort(fieldNames)
	local missingFields: { MissingField } = {}
	for _, field in fieldNames do
		local rowCount = 0
		for _ in missingRows[field] do
			rowCount += 1
		end
		table.insert(missingFields, {
			field = field,
			records = missingRecords[field],
			rows = rowCount,
		})
	end

	local outFilters: schema.RunsReportFilters? = nil
	if targetFilter or sinceFilter then
		outFilters = {
			target = targetFilter,
			since = sinceFilter,
		}
	end

	return {
		version = 1,
		filters = outFilters,
		records = matchedRecords,
		unreadable = unreadable,
		rows = runtime.jsonArray(rows),
		missingFields = runtime.jsonArray(missingFields),
	}
end

local function formatGateFailures(failures: { [string]: number }): string
	local names: { string } = {}
	for name in failures do
		table.insert(names, name)
	end
	if #names == 0 then
		return "-"
	end
	table.sort(names)
	local parts: { string } = {}
	for _, name in names do
		table.insert(parts, `{name}={failures[name]}`)
	end
	return table.concat(parts, ", ")
end

-- Formats a report as aligned columns, followed by missing-field counts and
-- unreadable record counts when present.
function report.render(data: Data): string
	local lines: { string } = {}
	if #data.rows == 0 then
		table.insert(lines, "no matching run records")
	else
		local headers = {
			"ROLE",
			"LAUNCHER",
			"MODEL",
			"RUNS",
			"ACCEPTED",
			"1ST-PASS",
			"MEAN-ATT",
			"GATE-FAILS",
			"TOTAL-COST",
			"MEAN-COST",
			"MEAN-TURNS",
			"MEAN-MIN",
		}
		local tableRows: { { string } } = { headers }
		for _, row in data.rows do
			table.insert(tableRows, {
				row.role,
				row.launcher,
				row.model,
				tostring(row.runs),
				tostring(row.accepted),
				tostring(row.firstAttemptPasses),
				if row.meanAttemptsToPass ~= nil then string.format("%.2f", row.meanAttemptsToPass) else "-",
				formatGateFailures(row.gateFailures),
				if row.totalCost ~= nil then string.format("$%.4f", row.totalCost) else "unknown",
				if row.meanCost ~= nil then string.format("$%.4f", row.meanCost) else "unknown",
				if row.meanTurns ~= nil then string.format("%.1f", row.meanTurns) else "unknown",
				if row.meanImplementMinutes ~= nil then string.format("%.2f", row.meanImplementMinutes) else "unknown",
			})
		end
		local widths: { number } = {}
		for col = 1, #headers do
			widths[col] = 0
		end
		for _, row in tableRows do
			for col, cell in row do
				if #cell > widths[col] then
					widths[col] = #cell
				end
			end
		end
		for _, row in tableRows do
			local parts: { string } = {}
			for col, cell in row do
				if col == #row then
					table.insert(parts, cell)
				else
					table.insert(parts, cell .. string.rep(" ", widths[col] - #cell + 2))
				end
			end
			table.insert(lines, table.concat(parts))
		end
	end
	if #data.missingFields > 0 then
		table.insert(lines, "")
		table.insert(lines, "missing fields:")
		for _, item in data.missingFields do
			table.insert(lines, `  {item.field}: {item.records} record(s), {item.rows} row(s)`)
		end
	end
	if data.unreadable > 0 then
		table.insert(lines, "")
		table.insert(lines, `unreadable record.json file(s): {data.unreadable}`)
	end
	return table.concat(lines, "\n")
end

return table.freeze(report)
