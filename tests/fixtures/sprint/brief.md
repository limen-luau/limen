---
id: say-hello
target: example
role: engineer
base: main
workflow: sprint
budget: { "usd": 1, "turns": 20 }
allow: ["lune run build.luau"]
milestone: 3_greetings
---

# Say hello to the world

## Read

`src/hello.txt` and `build.luau`.

## Scope

Change `src/hello.txt` so it reads "hello, world".

## Deferred

Everything in `docs/`.

## Traps

The build reads the environment.

## Done when

```sh fail-to-pass
test "$(cat src/hello.txt)" = "hello, world"
```

```sh
printf '%s' "$EXAMPLE_MARK"
```

## Flag

Anything in `docs/` that would need to change.
