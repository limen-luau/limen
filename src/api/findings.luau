--!strict
-- Published findings helper for pack checks (`require("@limen/findings")`).
-- Builds, encodes, and writes check findings documents matching
-- `schemas/finding.json`.

local runtime = require("./runtime")

export type Severity = "error" | "warning" | "info"

export type Finding = {
	path: string,
	line: number?,
	rule: string,
	message: string,
	severity: Severity,
	added: boolean,
}

export type Document = {
	version: number,
	check: string,
	findings: { Finding },
}

local findings = {}

findings.VERSION = 1

local function makeDirs(dir: string)
	local norm = string.gsub(string.gsub(dir, "\\", "/"), "/+$", "")
	if norm == "" or runtime.isDir(norm) then
		return
	end
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" and not string.match(parent, "^%a:$") then
		makeDirs(parent)
	end
	if not runtime.isDir(norm) then
		runtime.makeDir(norm)
	end
end

local function cloneFinding(item: Finding): Finding
	local copy: Finding = {
		path = item.path,
		rule = item.rule,
		message = item.message,
		severity = item.severity,
		added = item.added,
	}
	if item.line ~= nil then
		copy.line = item.line
	end
	return copy
end

-- Builds a findings document for `checkId` with an optional initial list.
function findings.document(checkId: string, items: { Finding }?): Document
	local list: { Finding } = {}
	if items then
		for _, item in items do
			table.insert(list, cloneFinding(item))
		end
	end
	return {
		version = findings.VERSION,
		check = checkId,
		findings = runtime.jsonArray(list),
	}
end

-- Appends one finding to `doc` and returns the added entry.
function findings.add(doc: Document, item: Finding): Finding
	local copy = cloneFinding(item)
	table.insert(doc.findings, copy)
	return copy
end

-- Encodes `doc` as canonical single-line JSON, marking empty lists as [].
function findings.encode(doc: Document): string
	local list: { Finding } = {}
	for _, item in doc.findings do
		table.insert(list, cloneFinding(item))
	end
	return runtime.jsonEncode({
		version = doc.version,
		check = doc.check,
		findings = runtime.jsonArray(list),
	})
end

-- Writes `doc` as JSON to `path`, creating parent directories when needed.
function findings.write(path: string, doc: Document)
	local norm = string.gsub(path, "\\", "/")
	local parent = string.match(norm, "^(.*)/[^/]+$")
	if parent and parent ~= "" then
		makeDirs(parent)
	end
	runtime.writeFile(path, findings.encode(doc) .. "\n")
end

return table.freeze(findings)
