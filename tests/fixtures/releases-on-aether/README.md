# Aether's release loop, as done by hand

Copied byte for byte from the Aether repository's history with `git show`; never edit these by hand.

- `start/`: the files at c0fc4db, the commit before the freeze.
- `expected/freeze/`: the files at 84bd9ed, the message of that commit, and the annotation of tag `v0.0.1`, which points at it.
- `expected/open-line/`: the files at cae26bd on `dev/rebuild` (a926253 opened the line at `0.1.0-dev`; cae26bd refreshed the lockfile it had missed, so opening a line includes the lockfile), and a926253's commit message.
- `expected/refs.json`: the tag, the branch and the inputs the steps take.
