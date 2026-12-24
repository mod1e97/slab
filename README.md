# slab

A small, fast code editor for macOS: tabs, file tree, project search, git with side-by-side diffs and a commit graph.
Written in Odin on plain AppKit and CoreText. No extensions, language servers or linting.

Measured on an M4 with `./bench.sh`, full-screen window: first frame about 80–100 ms after launch, about 60 MB of
memory (44 MB of that is the window's two pixel buffers). The first launch after a build is slower.

## Build

Needs macOS 14 or later (only tried on Apple silicon), [Odin](https://odin-lang.org) on the PATH, the Xcode command line tools, and JetBrains Mono.

    ./build.sh                                      # build/slab.app
    ./install.sh                                    # build, copy to /Applications, add the slab command
    slab FOLDER                                     # or a file, or nothing for the last folder
    test/run.sh                                     # scripted tests on throwaway repositories
    icon/make.sh                                    # redraw the icon after changing icon/icon.swift
    ./bench.sh FOLDER                               # startup time and memory

## Keys

| | |
|---|---|
| ⌘P, ⌃G | go to file, go to line |
| ⌘O, ⌘N | open folder or file, new file (`a/b/c.ts` makes the folders) |
| ⌘F, ⌘G, ⇧⌘G | find, next, previous |
| ⇧⌘F, ⇧⌘E, ⌃⇧G | search, files, source control |
| ⇧⌘H, ⌘↩ | replace in files, replace all (in the replace box; asks first) |
| ⌘W, ⇧⌘T, ⌘1–9 | close tab, reopen, switch |
| ⌘B, ⌘+, ⌘−, ⌘0 | sidebar, zoom |
| ⌘↩ | commit (in the message box; commits everything if nothing is staged) |

Files save themselves a second after the last edit. If a file also changed on disk, slab does not overwrite it.

In the search panel, the button on a file or a match replaces just that and opens the file, so ⌘Z undoes it.
Replace All changes files that are not open directly on disk; undo those with git.

## Code

- `main.odin` window, events, startup. `gfx.odin` glyph atlas and the renderer, which draws on the CPU into an IOSurface:
  a full frame takes 1–2 ms, and a Metal device alone cost more memory and startup time.
- `ui.odin` builds the whole frame from scratch each time something changes; nothing runs while idle.
- `app.odin` state and commands. `buffer.odin` text and undo. `highlight.odin` a hand-written highlighter.
- `project.odin` background jobs: git, search, file list, file watching. `diff.odin` line and word diffs.
- `test.odin` runs `test/*.txt` through the same input and drawing code, without a window.

Session files live in the folder `SLAB_STATE` names, or Application Support.

Not there: built-in terminal, multiple cursors, git marks in the gutter.

## License

MIT, see [LICENSE](LICENSE).
