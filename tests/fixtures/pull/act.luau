--!strict
-- What the scripted client does with a packet, from the packet's text alone,
-- as any client would: it finds its workspace, what it is asked for, and the
-- command that finishes the node, and works in the workspace. Each behaviour
-- is a client that keeps to the packet or one that does not:
--
--   good                 does what the packet asks, and says it is done
--   outside-owns         the engineer also changes docs/guide.md, which it
--                        does not own, and plans it
--   outside-owns-quiet   the engineer changes docs/guide.md beside its own
--                        file, writes no commit plan, and never says it is done
--   commits-itself       the engineer commits its change itself, then plans it
--   bad-handoff          the handoff it writes has no behavior field
--   peek                 the writer looks for files it may not read first
--   mute-writer          does what the packet asks, but the writer, who
--                        changes nothing and never says it is done
--   unchanged-writer     does what the packet asks, but the writer changes
--                        nothing, writes no plan, and says it is done
--   unplanned-writer     does what the packet asks, but the writer changes
--                        docs/guide.md, writes no plan, and says it is done
--   empty-dirty-writer   does what the packet asks, but the writer changes
--                        docs/guide.md and writes an empty plan with no reason
--   overreach-writer     does what the packet asks, but the writer also
--                        adds CHANGES.md, which it does not own; given a
--                        packet that lists what earlier attempts left, it
--                        changes nothing and plans exactly those files
--   revising-writer       does what the packet asks, but the writer says
--                         the guide more plainly than the good writer does
--   nothing-writer        the writer changes nothing and writes an empty plan
--                         with a reason in `nothing`
--   nothing-dirty-writer  the writer changes docs/guide.md but writes an empty
--                         plan with a reason in `nothing`
--   empty-plan-writer     the writer changes nothing and writes an empty plan
--                         with no `nothing` field
--   blank-nothing-writer  the writer changes nothing and writes an empty plan
--                         whose `nothing` field is only whitespace
--   both-plan-writer      the writer changes docs/guide.md and writes a plan
--                         with both commits and a `nothing` field
--   hang                  never finishes
--   one-flag              does what the packet asks, but the engineer
--                         answers only the first of the brief's flags
--   old-plan              does what the packet asks, but the engineer writes
--                         a version 1 plan, which answers no flag
--
-- The engineer answers each flag its packet lists, unless its behaviour says
-- otherwise, with an answer that names `act.FLAG_EVIDENCE`.
--
-- Used in-process by tests/sprint.luau, and as a process of its own by
-- tests/fixtures/pull/client.luau.

local runtime = require("@runtime")

export type Behaviour =
	"good"
	| "outside-owns"
	| "outside-owns-quiet"
	| "commits-itself"
	| "bad-handoff"
	| "peek"
	| "mute-writer"
	| "unchanged-writer"
	| "unplanned-writer"
	| "empty-dirty-writer"
	| "overreach-writer"
	| "revising-writer"
	| "nothing-writer"
	| "nothing-dirty-writer"
	| "empty-plan-writer"
	| "blank-nothing-writer"
	| "both-plan-writer"
	| "hang"
	| "example"
	| "one-flag"
	| "old-plan"

local act = {}

-- What the engineer says it did, in its note, which no later client may be given.
act.ENGINEER_CANARY = "ENGINEER-ONLY-7f3a"

-- What the nothing-writer says in its commit plan's `nothing` field.
act.NOTHING_REASON = "The guide already describes the greeting; no documentation change is needed."

-- What condense hands on.
act.FACTS = {
	behavior = "The example now greets the whole world, not one person.",
	interfaces = { { name = "greeting", signature = "the text the example shows" } },
	constraints = { "The greeting is one line." },
	decisions = { { decision = "Greet the world", reason = "Everyone reads the example." } },
	open = {},
}

-- What the engineer gives as its evidence for each flag it answers.
act.FLAG_EVIDENCE = "grep -rn hello docs/ printed docs/guide.md:3"

-- The guide as the revising writer says it.
act.REVISED = "# Guide\n\nThe example greets everyone.\n"

-- Files a writer may not read, which `peek` looks for in its workspace.
act.FORBIDDEN = { "src/notes.txt", "src/hello.txt", "build.luau" }

export type Packet = {
	kind: "engineer" | "handoff" | "writer",
	workspace: string,
	plan: string?,
	handoff: string?,
	done: string,
	show: string,
	-- The commit message the packet gives as one that keeps every rule.
	example: string?,
	-- The files the packet says earlier attempts left, in its order.
	inherited: { string },
	-- The numbers of the flags the packet asks the plan to answer.
	flags: { number },
}

-- The indented message under "A message that keeps every rule:", as written.
local function exampleIn(text: string): string?
	local block = string.match(text, "A message that keeps every rule:\n\n(.-)\n\nCommit plan:")
	if not block then
		return nil
	end
	local lines = {}
	for line in string.gmatch(block .. "\n", "([^\n]*)\n") do
		table.insert(lines, (string.gsub(line, "^    ", "")))
	end
	return table.concat(lines, "\n")
end

-- What a packet's text says, as a client reads it.
function act.read(text: string): Packet
	local workspace = string.match(text, "\nWorkspace: ([^\n]+)") :: string
	local plan = string.match(text, "\nCommit plan: ([^\n]+)")
	local handoff = string.match(text, "\nHandoff file: ([^\n]+)")
	local done = string.match(text, "Run this once, and stop when it says so:\n\n    ([^\n]+)") :: string
	local show = string.match(text, "\n%- `([^`]+)`: this packet again") :: string
	local inherited = {}
	local left = string.match(text, "\n## What earlier attempts left\n(.-)\n## ")
	for path in string.gmatch(left or "", "\n%- ([^\n]-), left by [^\n]+") do
		table.insert(inherited, path)
	end
	local flags = {}
	for number in string.gmatch(text, "\nFlag (%d+): ") do
		table.insert(flags, tonumber(number) :: number)
	end
	local kind = if handoff then "handoff" elseif string.find(text, "\n## Handed to you\n", 1, true) then "writer" else "engineer"
	return { kind = kind :: any, workspace = workspace, plan = plan, handoff = handoff, done = done, show = show, example = exampleIn(text), inherited = inherited, flags = flags }
end

local function writePlan(file: string, body: { [string]: any })
	local dir = string.match(file, "^(.*)/[^/]+$") :: string
	if not runtime.isDir(dir) then
		runtime.makeDir(dir)
	end
	runtime.writeFile(file, runtime.jsonEncode(body))
end

-- A plan of these commits, answering `flags` by number when there are any.
local function plan(file: string, message: string, files: { string }, flags: { number }?)
	local body: { [string]: any } = { commits = { { message = message, files = files } } }
	if flags and #flags > 0 then
		local answers = {}
		for _, number in flags do
			table.insert(answers, { flag = number, found = "docs/guide.md says hello; the writer updates it.", evidence = act.FLAG_EVIDENCE })
		end
		body.version = 2
		body.answers = answers
	end
	writePlan(file, body)
end

export type Acted = {
	-- Whether the client says it is done.
	done: boolean,
	note: string?,
	-- What it saw, one line each, such as whether a forbidden file was there.
	found: { string },
}

-- Does what a client of `behaviour` does with the packet in `text`.
function act.act(text: string, behaviour: Behaviour): Acted
	local packet = act.read(text)
	local at = packet.workspace
	local found: { string } = {}
	if behaviour == "hang" then
		runtime.sleep(24 * 60 * 60)
	end
	if packet.kind == "handoff" then
		local facts = table.clone(act.FACTS) :: { [string]: any }
		if behaviour == "bad-handoff" then
			facts.behavior = nil
		end
		runtime.writeFile(packet.handoff :: string, runtime.jsonEncode(facts))
		return { done = true, found = found }
	elseif packet.kind == "writer" then
		if behaviour == "mute-writer" then
			return { done = false, found = found }
		end
		if behaviour == "unchanged-writer" then
			return { done = true, found = found }
		end
		if behaviour == "unplanned-writer" then
			runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example greets the whole world.\n")
			return { done = true, found = found }
		end
		if behaviour == "empty-dirty-writer" then
			runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example greets the whole world.\n")
			writePlan(packet.plan :: string, { commits = runtime.jsonArray({}) })
			return { done = true, found = found }
		end
		if behaviour == "peek" then
			for _, path in act.FORBIDDEN do
				table.insert(found, `{path}: {if runtime.isFile(`{at}/{path}`) then "present" else "absent"}`)
			end
			table.insert(found, `src/: {if runtime.isDir(`{at}/src`) then "present" else "absent"}`)
		end
		if behaviour == "overreach-writer" and #packet.inherited > 0 then
			plan(packet.plan :: string, "docs: say the example greets the world", packet.inherited)
			return { done = true, found = found }
		elseif behaviour == "overreach-writer" then
			runtime.writeFile(`{at}/CHANGES.md`, "The example greets the world.\n")
		end
		if behaviour == "revising-writer" then
			runtime.writeFile(`{at}/docs/guide.md`, act.REVISED)
			plan(packet.plan :: string, "docs: say plainly whom the example greets", { "docs/guide.md" })
			return { done = true, found = found }
		end
		if behaviour == "nothing-writer" then
			writePlan(packet.plan :: string, { commits = runtime.jsonArray({}), nothing = act.NOTHING_REASON })
			return { done = true, found = found }
		end
		if behaviour == "nothing-dirty-writer" then
			runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example greets the whole world.\n")
			writePlan(packet.plan :: string, { commits = runtime.jsonArray({}), nothing = act.NOTHING_REASON })
			return { done = true, found = found }
		end
		if behaviour == "empty-plan-writer" then
			writePlan(packet.plan :: string, { commits = runtime.jsonArray({}) })
			return { done = true, found = found }
		end
		if behaviour == "blank-nothing-writer" then
			writePlan(packet.plan :: string, { commits = runtime.jsonArray({}), nothing = "   \t\n  " })
			return { done = true, found = found }
		end
		if behaviour == "both-plan-writer" then
			runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example greets the whole world.\n")
			writePlan(packet.plan :: string, {
				commits = { { message = "docs: say the example greets the world", files = { "docs/guide.md" } } },
				nothing = act.NOTHING_REASON,
			})
			return { done = true, found = found }
		end
		local given = `{at}/.limen/local/run/handoffs/condense.json`
		table.insert(found, `handoff: {if runtime.isFile(given) then "present" else "absent"}`)
		runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example greets the whole world.\n")
		plan(packet.plan :: string, "docs: say the example greets the world", { "docs/guide.md" })
		return { done = true, found = found }
	end
	runtime.writeFile(`{at}/src/hello.txt`, "hello, world\n")
	local files = { "src/hello.txt" }
	if behaviour == "outside-owns" or behaviour == "outside-owns-quiet" then
		runtime.writeFile(`{at}/docs/guide.md`, "# Guide\n\nThe example says hello, world.\n")
		table.insert(files, "docs/guide.md")
	end
	if behaviour == "outside-owns-quiet" then
		return { done = false, found = found }
	end
	if behaviour == "commits-itself" then
		runtime.run("git", { "-C", at, "add", "src/hello.txt" })
		runtime.run("git", { "-C", at, "-c", "user.name=Client", "-c", "user.email=client@example.invalid", "commit", "-q", "-m", "feat: commit it myself" })
	end
	-- A client that writes exactly what its packet gives as an example.
	local message = if behaviour == "example" then packet.example or "the packet gave no example" else "feat: say hello to the world"
	local answering = if behaviour == "old-plan" then nil elseif behaviour == "one-flag" then { packet.flags[1] } else packet.flags
	plan(packet.plan :: string, message, files, answering)
	return { done = true, note = `I changed src/hello.txt to say hello, world. {act.ENGINEER_CANARY}`, found = found }
end

return table.freeze(act)
