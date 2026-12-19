--!strict
-- A run directory, read through whatever file tools the caller has: the
-- runner reads it with the runtime, and a node with no harness, such as one
-- that renders a record, with the tools it was handed. Records past the
-- checkpoint, written by a visit the run did not live to checkpoint, are not
-- part of the run.

local types = require("./types")

export type Io = {
	read readFile: (path: string) -> string,
	read isFile: (path: string) -> boolean,
	read listDir: (path: string) -> { string },
	read jsonDecode: (text: string) -> unknown,
}

local view = {}

function view.read(io: Io, dir: string): types.View
	local function decode(path: string): any
		return io.jsonDecode(io.readFile(path))
	end
	local cp = decode(`{dir}/state.json`) :: types.Checkpoint
	local records: { types.NodeRecord } = {}
	for _, name in io.listDir(`{dir}/nodes`) do
		local record = decode(`{dir}/nodes/{name}`) :: types.NodeRecord
		if record.n <= cp.sequence then
			table.insert(records, record)
		end
	end
	table.sort(records, function(a: types.NodeRecord, b: types.NodeRecord): boolean
		return a.n < b.n
	end)
	local awaiting = if io.isFile(`{dir}/awaiting.json`) then decode(`{dir}/awaiting.json`) :: types.Awaiting else nil
	local run = decode(`{dir}/run.json`) :: types.Run
	run.pins = run.pins or {}
	return { dir = dir, run = run, checkpoint = cp, records = records, awaiting = awaiting }
end

return table.freeze(view)
