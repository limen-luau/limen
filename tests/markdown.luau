--!strict
-- Direct tests for the Markdown block parser (`@markdown`): front matter and
-- titles, paragraph and inline preservation, list continuations, tables and
-- fenced code, callout syntaxes, curly-quote normalization, inline tooltip
-- stripping, and skipped HTML/Markdoc lines. Run from tests/run.

local markdown = require("@markdown")

type Report = (ok: boolean, label: string, detail: string) -> ()

return function(report: Report)
	-- Front matter, leading H1 as title, and body headings.
	local front = table.concat({
		"---",
		'title: "Guide"',
		"id: sample",
		"---",
		"",
		"# Repeated title",
		"",
		"Intro paragraph.",
		"",
		"## Section two",
		"### Subsection",
	}, "\n")
	local page = markdown.parse(front)
	report(
		page.frontmatter.title == "Guide"
			and page.frontmatter.id == "sample"
			and page.title == "Repeated title"
			and #page.blocks == 3
			and page.blocks[1].kind == "paragraph"
			and page.blocks[1].line == 8
			and page.blocks[1].text == "Intro paragraph."
			and page.blocks[2].kind == "heading"
			and page.blocks[2].level == 2
			and page.blocks[2].line == 10
			and page.blocks[2].text == "Section two"
			and page.blocks[3].kind == "heading"
			and page.blocks[3].level == 3
			and page.blocks[3].line == 11
			and page.blocks[3].text == "Subsection",
		"front matter parses, a leading H1 sets the title instead of a body heading, and body headings keep level and line",
		`title={tostring(page.title)}, blocks={#page.blocks}`
	)

	-- Paragraphs join wrapped lines and keep inline code spans and links verbatim.
	local inline = markdown.parse("Call `run_all(1, 2)` and read\n[the guide](https://example.test/guide) next.")
	local inlineText = if inline.blocks[1] then inline.blocks[1].text else ""
	report(
		#inline.blocks == 1
			and inline.blocks[1].kind == "paragraph"
			and inlineText == "Call `run_all(1, 2)` and read [the guide](https://example.test/guide) next.",
		"a paragraph joins wrapped lines and preserves inline code spans and links",
		inlineText
	)

	-- An indented line continues its list item.
	local list = markdown.parse(table.concat({
		"- First line",
		"  continued here.",
		"2. Second item",
		"   also continued.",
	}, "\n"))
	report(
		#list.blocks == 2
			and list.blocks[1].kind == "item"
			and list.blocks[1].line == 1
			and list.blocks[1].text == "First line continued here."
			and list.blocks[2].kind == "item"
			and list.blocks[2].line == 3
			and list.blocks[2].text == "Second item also continued.",
		"an indented line continues its list item",
		`blocks={#list.blocks}; first={if list.blocks[1] then list.blocks[1].text else "none"}`
	)

	-- A table counts body rows and a fence keeps its language.
	local structured = markdown.parse(table.concat({
		"| Key | Value |",
		"| :--- | :--- |",
		"| one | 1 |",
		"| two | 2 |",
		"",
		"```luau",
		"# not a heading",
		"```",
		"",
		"~~~sh",
		"echo ok",
		"~~~",
	}, "\n"))
	report(
		#structured.blocks == 1
			and structured.blocks[1].kind == "table"
			and structured.blocks[1].line == 1
			and structured.blocks[1].rows == 2
			and #structured.fences == 2
			and structured.fences[1].line == 6
			and structured.fences[1].lang == "luau"
			and structured.fences[2].line == 10
			and structured.fences[2].lang == "sh",
		"a table counts body rows and a fence keeps its language and line",
		`rows={if structured.blocks[1] then tostring(structured.blocks[1].rows) else "none"}, fences={#structured.fences}`
	)

	-- A callout in each syntax is a quote without its label.
	local callouts = markdown.parse(table.concat({
		"> [!NOTE]",
		"> First callout body.",
		"",
		"> **Info:** Second callout body.",
		"",
		"> #### Heading label",
		"> - Third callout body.",
		"",
		"> Bare quote body.",
	}, "\n"))
	local quoteTexts = {}
	local allQuotes = #callouts.blocks == 4
	for _, block in callouts.blocks do
		allQuotes = allQuotes and block.kind == "quote"
		table.insert(quoteTexts, block.text)
	end
	report(
		allQuotes
			and quoteTexts[1] == "First callout body."
			and quoteTexts[2] == "Second callout body."
			and quoteTexts[3] == "Third callout body."
			and quoteTexts[4] == "Bare quote body.",
		"a callout in each syntax is a quote without its label",
		table.concat(quoteTexts, " | ")
	)

	-- Curly quotes straighten and an inline tooltip is dropped.
	local normalized = markdown.parse(
		"\u{2018}Don\u{2019}t\u{2019} skip \u{201C}quoted\u{201D}\u{00A0}*tokens* (A definition with (nested) words) here."
	)
	local normText = if normalized.blocks[1] then normalized.blocks[1].text else ""
	report(
		#normalized.blocks == 1 and normText == "'Don't' skip \"quoted\" *tokens* here.",
		"curly quotes straighten and an inline tooltip is dropped",
		normText
	)

	-- HTML comments, Markdoc tags, and standalone HTML tags are skipped.
	local skipped = markdown.parse(table.concat({
		"<!-- hidden",
		"still hidden -->",
		"{% note %}",
		"<div>",
		"Visible text.",
		"</div>",
	}, "\n"))
	report(
		#skipped.blocks == 1
			and skipped.blocks[1].kind == "paragraph"
			and skipped.blocks[1].line == 5
			and skipped.blocks[1].text == "Visible text.",
		"HTML comments, Markdoc tags, and standalone HTML tag lines are skipped",
		if skipped.blocks[1] then `{skipped.blocks[1].line}:{skipped.blocks[1].text}` else "none"
	)
end
