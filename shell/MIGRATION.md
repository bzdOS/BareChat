# Shell migration: how `shell/` replaces the top-level platform runners

## The law it answers

One tree, one build: the application has a single build whose output replaces
the previous one. The shell project therefore must not become a second
parallel production build — it is the replacement, and the old runners are
removed when the switch happens.

## Why both builds exist right now

The top-level platform folders (`android/`, `ios/`, `linux/`, `macos/`, …)
are frozen: the freeze latch allows deletion only, and deletion happens per
the freeze plan **after** the build has been switched to the shell. Until
then the top-level build is the production build and keeps working untouched;
`shell/` is the incoming build, proven platform by platform (Linux first).

Coexistence is a transition state with a defined end, not a steady state:
nothing new is added to the frozen folders (deletion only), and no shell
feature is implemented twice.

## Switch plan

1. Shell build for a platform is proven: it builds, starts the client and
   renders the chat list (debug log + frame + version-consistency gate).
2. The build is switched to the shell for that platform (packaging and
   release entry points read the shell output instead of the top-level one).
3. Once every shipped platform has switched, the frozen top-level platform
   folders are deleted — the freeze latch allows exactly that — leaving one
   build: `shell/`.

Until step 3 completes, `BINARY_NAME barechat_shell` (shell build) and the
top-level runner binary are two stages of one migration: the old one is
scheduled for deletion by the freeze plan, not extended.
