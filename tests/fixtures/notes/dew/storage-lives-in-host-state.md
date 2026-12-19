---
anchors:
  - host/src/capabilities.rs#HostState
---

# Where Storage lives

An applet's `desktop.Storage` is a table of strings held in `HostState`, the
state every capability an applet was granted reads and writes. Its `get` and
`set` close over the applet's own `Arc<Mutex<HostState>>`, so two applets never
share a key, and a key is only ever a string mapped to a string.

`HostState` is made fresh, with `HostState::default()`, each time an applet is
loaded, in `load_applet`. Storage therefore starts empty at every load and
lasts as long as that load: nothing is written to disk, and closing the applet
loses every value it set. An applet that needs a value to survive cannot have
it today.

Making storage persist changes this state's lifetime, not the API an applet
sees: `get` and `set` stay synchronous and string to string, and what changes
is where the map is loaded from and when it is written.
