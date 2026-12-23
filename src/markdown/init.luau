--!strict
-- Reads a Markdown page into blocks: front matter, fenced code, headings, list
-- items, table rows, quotes and paragraphs. Each block keeps the line it starts
-- on.
--
-- Three sites' conventions are normalized here:
--   - A title is front matter `title`, or a leading H1 (Roblox and Stripe repeat
--     the title as an H1). It is not a heading of the body.
--   - Every quote is a callout. Alert syntax writes `> [!NOTE]`, Roblox `> **Info:**` and
--     Stripe `> #### Title` or a bare quote; none of the three quotes anything
--     else. The label is dropped from the callout's prose.
--   - Stripe's export writes a glossary term's tooltip inline, as
--     `*term* (Definition...)`. On the site it is a tooltip, not reading flow,
--     so the parenthesis is dropped.
-- Curly quotes become straight ones, so "don't" is one word on every site.

export type Block = {
	kind: "heading" | "paragraph" | "item" | "quote" | "table",
	line: number,
	-- The block's Markdown, lines joined by spaces. For a quote, without `>`
	-- markers or a callout label.
	text: string,
	-- Heading level, 1 to 6; 0 for other blocks.
	level: number,
	-- Body rows, for a table; 0 for other blocks.
	rows: number,
}

export type Fence = { line: number, lang: string }

export type Page = {
	title: string?,
	frontmatter: { [string]: string },
	blocks: { Block },
	fences: { Fence },
}

local markdown = {}

local CURLY: { [string]: string } = {
	["\u{2018}"] = "'",
	["\u{2019}"] = "'",
	["\u{201C}"] = '"',
	["\u{201D}"] = '"',
	["\u{00A0}"] = " ",
}

local function normalize(text: string): string
	text = string.gsub(text, "\r\n", "\n")
	for from, to in CURLY do
		text = string.gsub(text, from, to)
	end
	return text
end

local function trim(text: string): string
	return (string.match(text, "^%s*(.-)%s*$")) :: string
end

-- Drops `(Definition...)` after an italic `*term*`, matching nested parentheses.
local function dropTooltips(text: string): string
	local out, at = {}, 1
	while true do
		local from, to = string.find(text, "%*[^%*%s][^%*]-%* %(%u", at)
		if not from then
			break
		end
		local open = (to :: number) - 1
		local depth, close = 0, nil
		for index = open, #text do
			local char = string.sub(text, index, index)
			if char == "(" then
				depth += 1
			elseif char == ")" then
				depth -= 1
				if depth == 0 then
					close = index
					break
				end
			end
		end
		if not close then
			break
		end
		table.insert(out, string.sub(text, at, open - 2))
		at = close + 1
	end
	table.insert(out, string.sub(text, at))
	return table.concat(out)
end

-- The label a callout opens with, removed: `[!NOTE]`, `**Info:**`, `#### Title`.
local function dropCalloutLabel(text: string): string
	text = string.gsub(text, "^%[!%u+%]%s*", "")
	text = string.gsub(text, "^%*%*%a+:%*%*%s*", "")
	return text
end

function markdown.parse(source: string): Page
	local lines = string.split(normalize(source), "\n")
	local frontmatter: { [string]: string } = {}
	local blocks: { Block } = {}
	local fences: { Fence } = {}
	local title: string? = nil

	local first = 1
	if lines[1] == "---" then
		for index = 2, #lines do
			if lines[index] == "---" then
				local currentKey: string? = nil
				for at = 2, index - 1 do
					local key, value = string.match(lines[at], "^([%w_%-%.]+):%s*(.-)%s*$")
					if key and value then
						frontmatter[key] = (string.gsub(string.gsub(value, '^["\']', ""), '["\']$', ""))
						currentKey = key
					elseif currentKey and string.match(lines[at], "^%s+%S") then
						local line = string.match(lines[at], "^%s*(.-)%s*$") :: string
						local existing = frontmatter[currentKey]
						frontmatter[currentKey] = if existing == "" then line else `{existing}\n{line}`
					else
						currentKey = nil
					end
				end
				first = index + 1
				break
			end
		end
	end
	title = frontmatter.title

	local current: Block? = nil
	local labelSeen = false
	local function flush()
		if current then
			current.text = trim(dropTooltips(current.text))
			table.insert(blocks, current)
		end
		current = nil
	end
	local function start(kind: "paragraph" | "item" | "quote" | "table", line: number, text: string)
		flush()
		current = { kind = kind, line = line, text = text, level = 0, rows = 0 }
	end

	local fence: string? = nil
	local titled = false
	local comment = false
	for index = first, #lines do
		local text = lines[index]
		if fence then
			if string.sub(trim(text), 1, #fence) == fence then
				fence = nil
			end
			continue
		end
		local marker, lang = string.match(text, "^%s*(```+)%s*([^%s`]*)")
		if not marker then
			marker, lang = string.match(text, "^%s*(~~~+)%s*(%S*)")
		end
		if marker then
			flush()
			fence = marker
			table.insert(fences, { line = index, lang = lang or "" })
			continue
		end
		if comment or string.find(text, "<!--", 1, true) then
			comment = not string.find(text, "-->", 1, true)
			continue
		end
		local stripped = trim(text)
		if stripped == "" then
			flush()
			continue
		end
		-- Markdoc tags, and lines that are only HTML tags, carry no prose.
		if string.match(stripped, "^{%%.*%%}$") or string.match(stripped, "^<[/%a][^>]*>$") then
			flush()
			continue
		end

		local quoted = string.match(text, "^%s*>%s?(.*)$")
		if quoted then
			if not (current and current.kind == "quote") then
				start("quote", index, "")
				labelSeen = false
			end
			local inner = trim(quoted)
			if not labelSeen and inner ~= "" then
				labelSeen = true
				-- A callout's title is a heading inside the quote, not a heading of the page.
				inner = if string.match(inner, "^#+%s") then "" else dropCalloutLabel(inner)
			end
			inner = string.gsub(inner, "^[-*+]%s+", "")
			if inner ~= "" then
				local block = current :: Block
				block.text = if block.text == "" then inner else block.text .. " " .. inner
			end
			continue
		end

		local hashes, heading = string.match(text, "^(#+)%s+(.-)%s*#*%s*$")
		if hashes and #hashes <= 6 then
			flush()
			if #hashes == 1 and #blocks == 0 and not titled then
				-- A leading H1 is the title, whether or not front matter repeats it.
				title = heading
				titled = true
			else
				local block: Block = { kind = "heading", line = index, text = heading :: string, level = #hashes, rows = 0 }
				table.insert(blocks, block)
			end
			continue
		end

		local item = string.match(text, "^%s*[-*+]%s+(.*)$") or string.match(text, "^%s*%d+[.)]%s+(.*)$")
		if item then
			start("item", index, item)
			continue
		end

		if string.match(stripped, "^|") then
			if not (current and current.kind == "table") then
				start("table", index, "")
			end
			local block = current :: Block
			-- The first row is the header and the second the separator; the rest are body.
			if not string.match(stripped, "^|[%s:|%-]+|?$") then
				if block.text == "" then
					block.text = stripped
				else
					block.rows += 1
				end
			end
			continue
		end

		-- An indented line under a list item continues it.
		if current and current.kind == "item" and string.match(text, "^%s%s") then
			current.text ..= " " .. stripped
			continue
		end
		if current and current.kind == "paragraph" then
			current.text ..= " " .. stripped
		else
			start("paragraph", index, stripped)
		end
	end
	flush()

	return { title = title, frontmatter = frontmatter, blocks = blocks, fences = fences }
end

return table.freeze(markdown)
