# slab

A small, fast code editor for macOS: tabs, file tree, project search, git with side-by-side diffs and a commit graph.
Written in Odin on plain AppKit and CoreText. No extensions, language servers or linting.

Measured on an M4 with `./bench.sh`, full-screen window: first frame about 100 ms after launch, about 65 MB of
memory (44 MB of that is the window's two pixel buffers). The first launch after a build is slower.

## Download

[slab.zip](https://github.com/mod1e97/slab/releases/latest/download/slab.zip), for Apple silicon and macOS 14 or later.
Unzip it and move slab to Applications. It is not notarized by Apple, so macOS blocks the first launch: try to open it
once, then allow it under System Settings → Privacy & Security → Open Anyway. Or build it yourself, below.

Git features need git, which comes with the Xcode command line tools (`xcode-select --install`).
Code is shown in [JetBrains Mono](https://www.jetbrains.com/lp/mono/) if it is installed, otherwise in Menlo.

## Build

Needs macOS 14 or later (only tried on Apple silicon), [Odin](https://odin-lang.org) on the PATH, and the Xcode command line tools.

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
| ⌘R | switch repository, when the folder holds several |
| ⌘O, ⌘N | open folder or file, new file (`a/b/c.ts` makes the folders) |
| ⌘F, ⌘G, ⇧⌘G | find in the file or the diff, next, previous; without find, the next and previous change of a diff |
| ⇧⌘F, ⇧⌘E, ⌃⇧G | search in files, files, source control |
| ⇧⌘H, ⌘↩ | replace in files, replace all in files (in the replace box; asks first) |
| ⌘W, ⇧⌘T, ⌘1–9 | close tab, reopen, switch |
| ⌘B, ⌘+, ⌘−, ⌘0 | sidebar, zoom in, out, actual size (the whole window) |
| ⌘↩ | commit (in the message box; commits everything if nothing is staged) |
| ⇥, ⇧⇥, esc | from a list, a field or a button to the next one; back to the text (there, esc and then ⇥ leaves it) |
| ⌃↩ | the menu of a row or a tab, as with the right button |
| ↑ ↓ ← →, space, ↩ | in the lists of the sidebar: move, fold, look at a file, open it |

Every command but ⌘1–9 is also in the menu bar.

A diff shows both sides next to each other, or the removed lines above the added ones where the window is too narrow for that.
The button at its top, or Diff Side by Side in the View menu, changes that.
In a diff the arrows scroll. The text of either side can be selected and copied, with the mouse or with ⇧ and the arrows;
⌘← and ⌘→ go to a side. ↩ opens the file.

### Several repositories

Open a folder that holds repositories, such as `~/code`, and they are all in one window. One of them is current: the one
of the tab you click, or the one you pick with ⌘R. Commits, the graph, ⌘P and search are about that one. ⌘P looks in the
others when it finds nothing, and "All Repositories" in the search panel searches everywhere. Source control lists the staged
and unstaged changes of all of them; staging, discarding or opening one there makes its repository current. Only repositories
directly inside the folder count.

If the folder is a repository itself, those inside it are listed too: up to two folders down, also when it ignores them,
but not in `vendor` or `node_modules`.

## Good to know

Colors follow the system: light or dark, and stronger with Increase Contrast. Everything works with the keyboard alone, and
is described to VoiceOver. A divider moves with the arrows once ⇥ is on it; ↩ or a double click puts it back.

The branch in the status bar switches branches. Type a name that does not exist to create it.

When a pull stops at a conflict, Resolve Conflict opens the file at the first one. Edit it and stage it, and the same button
finishes the merge or the rebase. Abort goes back to how it was before the pull.

Files save themselves a second after the last edit. If a file also changed on disk, slab does not overwrite it.

In the search panel, the button on a file or a match replaces just that and opens the file, so ⌘Z undoes it.
Replace All changes files that are not open directly on disk, in the background; undo those with git.

## Code

- `main.odin` window, events, startup. `gfx.odin` glyph atlas and the renderer, which draws on the CPU into an IOSurface:
  a full frame takes 1–2 ms, and a Metal device alone cost more memory and startup time.
- `ui.odin` builds the whole frame from scratch each time something changes; nothing runs while idle.
- `items.odin` what is on screen, for Tab, the lists and tooltips. `access.odin` gives the same to VoiceOver.
- `app.odin` state and commands. `buffer.odin` text and undo. `highlight.odin` a hand-written highlighter.
- `project.odin` background jobs: git, search, file list, file watching. `diff.odin` line and word diffs.
- `test.odin` runs `test/*.txt` through the same input and drawing code, without a window.

Session files live in the folder `SLAB_STATE` names, or Application Support.

Not there: built-in terminal, multiple cursors, git marks in the gutter, scripts written from right to left or with joined
letters (they are shown letter by letter).

## License

MIT, see [LICENSE](LICENSE).
