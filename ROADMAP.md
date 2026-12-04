# Roadmap

The ten from 1.11.0 are closed: nine built and tested, one dropped with its reason.
The next list starts here, in the same shape — one change per line, an acceptance
line each, and the measurement that decided it.

Status: `[ ]` planned · `[~]` dropped (with the reason on the line) · `[x]` done.

## The ten

- [x] **1. A download's size on its row.** 61 of 96 folder rows point at an archive
      or an installer and show nothing where the unpacked games show `684 MB`. The
      size is `stat()` on the file the row already names — no `du`, no cache.
      *Done:* a download carries its bytes (the filter's number); the row keeps the
      size the classifier measured rather than printing a second one.
- [x] **2. `size:` in the filter.** "What is eating the disk" is a question about
      the list, and the filter is where questions about the list already go:
      `size:>5GB`, `size:<500MB`. Needs the row to carry bytes, which #1 gives it.
      *Done:* `size:>5gb`, `size:<500mb`, both bounds at once; a row with no number
      matches neither.
- [x] **3. Hide a row from the panel.** `hiddenIds` is the one setting that still
      needs `omarchy bar set` in a terminal; the row already shows its id on hover.
      *Done:* a hover-only **Hide** writes `hiddenIds` through the bar; measured
      107 rows → 106 → 107 with the same list cleared again.

## After

- [x] **4. Open the game's folder.** Saves and prefixes live in `~/Games/<game>` and
      `~/.local/share/gameshelf/wine/<name>-<hash>`; the row names them, nothing
      opens them.
- [x] **5. Fold everything** (`Ctrl+Shift+←`). `Ctrl+→` already opens every fold;
      the other direction is how you start over at the top of 107 rows.
- [~] **6. Hide the dead shortcuts — dropped.** The one error line left (8 shortcuts
      pointing at files that are gone) planned as a "hide them" button. It cannot be
      done: `hiddenIds` hides rows, and a dead shortcut makes no row, so the error
      line is the only report. A button there would hide the one warning and leave
      the mess.
- [x] **7. A letter tile where there is no picture.** 23 rows are blank on the left;
      a coloured square with the first letter costs no network and no theme key.
- [x] **8. Played time in the bar's tooltip.** The number exists in `launched.json`
      and shows on rows; the tooltip still only counts.
- [x] **9. Remember the scroll position.** With Recent on top the list starts at the
      top on every open, which is wrong once you were reading the F's.
- [x] **10. Launch arguments per game** (`-windowed`, `-dx11`). A hover-only **Args**
      opens a field; the words go on the end of that row's argv, split like a shell
      would. Own file (`args.json`) so the engine store keeps its shape. A launcher
      row takes none: arguments appended to a `steam://` URL are arguments to nothing.

## Where the line is

- **Not doing:** removing dead shortcuts from `shortcuts.vdf` (Steam's file, needs
  Steam closed, a broken VDF costs every shortcut), name-matching games against
  ProtonDB for non-Steam titles (a wrong green is worse than none), micro-tuning the
  scan (0.18 s), and a gamepad/TV mode (a different product).
- **Known limits** are listed at the end of [README.md](README.md#known-limits); they
  are the places where the honest answer is "this is what we can see from here".
