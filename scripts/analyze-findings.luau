--!strict
-- Classifies lines from `luau-lsp analyze` output into errors, lints, and
-- ignored bracketed log lines.

export type Category = "error" | "lint"

export type Finding = {
	line: string,
	file: string,
	row: number,
	col: number,
	kind: string,
	category: Category,
	message: string,
}

export type Summary = {
	ok: boolean,
	errors: number,
	lints: number,
	findings: { Finding },
	lines: { string },
}

local findings = {}

-- luau-lsp logs its configuration loading at INFO and WARN inside leading brackets.
function findings.isLogLine(line: string): boolean
	return string.match(line, "^%[") ~= nil
end

-- Parses one luau-lsp finding line (`file(line,col): Kind: message`), or nil.
function findings.classifyLine(line: string): Finding?
	if findings.isLogLine(line) then
		return nil
	end
	local file, rowText, colText, kind, message = string.match(line, "^(.-)%((%d+),(%d+)%):%s*([%w_]+):%s*(.*)$")
	if not file or file == "" or not rowText or not colText or not kind or not message then
		return nil
	end
	local row = tonumber(rowText)
	local col = tonumber(colText)
	if not row or not col then
		return nil
	end
	local category: Category = if string.match(kind, "Error$") then "error" else "lint"
	return {
		line = line,
		file = file,
		row = row,
		col = col,
		kind = kind,
		category = category,
		message = message,
	}
end

-- Scans output streams from `luau-lsp analyze` and counts errors and lints.
function findings.collect(streams: { string }, processOk: boolean?): Summary
	local found: { Finding } = {}
	local kept: { string } = {}
	local errors = 0
	local lints = 0
	for _, stream in streams do
		for line in string.gmatch(stream, "[^\r\n]+") do
			if not findings.isLogLine(line) then
				table.insert(kept, line)
				local classified = findings.classifyLine(line)
				if classified then
					table.insert(found, classified)
					if classified.category == "error" then
						errors += 1
					else
						lints += 1
					end
				end
			end
		end
	end
	local ok = (if processOk == nil then true else processOk) and errors == 0 and lints == 0
	return {
		ok = ok,
		errors = errors,
		lints = lints,
		findings = found,
		lines = kept,
	}
end

local function countLabel(count: number, singular: string): string
	return if count == 1 then `1 {singular}` else `{count} {singular}s`
end

function findings.formatSummary(summary: Summary): string
	local counts = `{countLabel(summary.errors, "error")}, {countLabel(summary.lints, "lint")}`
	if summary.ok then
		return `luau-lsp analyze: {counts}`
	end
	return `luau-lsp analyze failed: {counts}`
end

return table.freeze(findings)
