--!strict
-- Published comment reader for pack checks (`require("@limen/comments")`).
-- Extracts comment lines with kind (doc, module, implementation) and block
-- numbers for supported languages; returns nil for unsupported file paths.

local comments = require("../notes/comments")

export type Kind = comments.Kind
export type Line = comments.Line

-- Returns every comment line of `text` for `path`'s language, or nil when
-- `path` is not in a supported language.
local function lines(path: string, text: string): { Line }?
	if not comments.language(path) then
		return nil
	end
	return comments.lines(path, text)
end

return table.freeze({
	language = comments.language,
	kind = comments.kind,
	lines = lines,
	blocks = comments.blocks,
})
