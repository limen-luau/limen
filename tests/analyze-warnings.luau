--!strict
-- Verifies the luau-lsp finding classifier shared with scripts/analyze.luau:
-- lint findings (such as LocalShadow) fail alongside *Error findings, bracketed
-- log lines are ignored, and the summary line counts both errors and lints.
--
-- Run from tests/run or tests/only analyze-warnings.

local analyzeFindings = require("../scripts/analyze-findings")

type Report = (ok: boolean, label: string, detail: string) -> ()

return function(report: Report)
	local shadowLine = "src/planning/record.luau(317,9): LocalShadow: Variable 'run' shadows previous declaration at line 163"
	local shadow = analyzeFindings.collect({ shadowLine .. "\n" }, true)
	local shadowSummary = analyzeFindings.formatSummary(shadow)
	report(
		not shadow.ok
			and shadow.errors == 0
			and shadow.lints == 1
			and #shadow.findings == 1
			and shadow.findings[1].kind == "LocalShadow"
			and shadow.findings[1].category == "lint"
			and string.find(shadowSummary, "0 errors, 1 lint", 1, true) ~= nil,
		"a LocalShadow line counts as a lint finding and fails even when luau-lsp exits 0",
		shadowSummary
	)

	local typeErrorLine = "src/example.luau(12,5): TypeError: Type 'string' could not be converted into 'number'"
	local typeError = analyzeFindings.collect({ typeErrorLine .. "\n" }, false)
	local typeErrorSummary = analyzeFindings.formatSummary(typeError)
	report(
		not typeError.ok
			and typeError.errors == 1
			and typeError.lints == 0
			and #typeError.findings == 1
			and typeError.findings[1].kind == "TypeError"
			and typeError.findings[1].category == "error"
			and string.find(typeErrorSummary, "1 error, 0 lints", 1, true) ~= nil,
		"a TypeError line counts as an error finding and fails",
		typeErrorSummary
	)

	local logsOnly = analyzeFindings.collect({
		"[INFO] Loading .luaurc configuration\n[WARN] src/example.luau(1,1): TypeError: bracketed log line is not a finding\n",
		"[WARN] Ignoring unknown flag\n",
	}, true)
	local logsSummary = analyzeFindings.formatSummary(logsOnly)
	report(
		logsOnly.ok
			and logsOnly.errors == 0
			and logsOnly.lints == 0
			and #logsOnly.findings == 0
			and #logsOnly.lines == 0
			and string.find(logsSummary, "0 errors, 0 lints", 1, true) ~= nil,
		"bracketed log lines are ignored and pass with zero findings",
		logsSummary
	)

	local mixed = analyzeFindings.collect({
		"[INFO] Starting analysis\n" .. shadowLine .. "\n",
		"[WARN] Loaded aliases\n" .. typeErrorLine .. "\nsrc/example.luau(20,1): SyntaxError: Expected 'end'\n",
	}, false)
	local mixedSummary = analyzeFindings.formatSummary(mixed)
	report(
		not mixed.ok
			and mixed.errors == 2
			and mixed.lints == 1
			and #mixed.findings == 3
			and #mixed.lines == 3
			and string.find(mixedSummary, "2 errors, 1 lint", 1, true) ~= nil,
		"mixed output counts errors and lints separately while dropping bracketed log lines",
		mixedSummary
	)

	local processFailed = analyzeFindings.collect({ "[WARN] luau-lsp aborted\n" }, false)
	local failedSummary = analyzeFindings.formatSummary(processFailed)
	report(
		not processFailed.ok
			and processFailed.errors == 0
			and processFailed.lints == 0
			and string.find(failedSummary, "0 errors, 0 lints", 1, true) ~= nil,
		"a non-zero luau-lsp exit still fails even without parsed findings",
		failedSummary
	)
end
