# AsciiPlay for macOS

## The experience

Select a recording in Finder and press Space. A dark window opens on that display, already playing, with a strip of desktop visible around it. The terminal is the main surface. A small floating transport shows elapsed time and duration, then fades away. At the end, the last frame stays exactly where it is. Press Escape once, even in full screen, and the window disappears. When opened from Finder, focus returns to Finder with the original file selected.

Ship a local, read-only macOS 14+ app, universal for Apple silicon and Intel. Double-click, Open With, drag onto the app icon, and File → Open all lead to the same player. Use the filename as the accessible window title. Opening the app without a file shows the native open panel. Cancel leaves no empty playback window.

## Who owns the Space key

The exact dismissal contract requires an app-owned AppKit window. Finder owns its Quick Look panel and can dismiss it on another Space press or change its contents as the selection changes. A Quick Look preview extension supplies content inside that panel. Implement two entry paths with visibly distinct setup semantics. [Apple’s Quick Look preview controller](https://developer.apple.com/documentation/quicklookui/qlpreviewingcontroller)

1. **Finder Space integration** is an opt-in, signed background helper registered through Service Management. On first launch show “Use Space in Finder” with Enable and Later. Explain that the helper recognizes Space on selected recordings and opens the player. Guide the user through the macOS permissions actually required by the signed build for an active keyboard event tap and Finder selection inspection. Show enabled, permission needed, and disabled states in Settings. Recheck after returning from System Settings. Turning it off removes the tap and login registration.
2. **System Quick Look** is a bundled view-based preview extension for the imported asciicast file type. With integration off, Finder Space gets a playable recording inside the system panel, subject to Finder’s sizing, focus, and shortcuts. With the extension unavailable, Open With → AsciiPlay still gives the complete player. Register the same imported UTI and filename tag `.cast` in the relevant targets and declare Viewer role in the app. Respect the user’s default app choice.

**First implementation gate:** on real macOS hardware, prove the first path with signed binaries before polishing the player. Use a session event tap and Accessibility observations of Finder’s focused window, focused element, and selection. Resolve a single local regular file URL from the selected item. Verify icon, list, column, gallery, and desktop selection. Cache verified state outside the tap callback, invalidate on changes, and pass the event through whenever freshness or focus is uncertain. Never block keyboard delivery waiting for Finder, disk, or app launch. Test rapid selection changes specifically. If a view cannot provide reliable selection through public APIs, document that view as unsupported and let Finder handle Space there. Treat a failure on the ordinary Finder file views as an open release blocker for exact Space mode.

Consume only a matched unmodified Space press, its repeats, and its paired release. Require Finder frontmost, a browsing surface focused, and exactly one verified .cast file (case-insensitive). Pass through renaming, search fields, dialogs, existing Quick Look panels, multiple selections, directories, and other apps. Dispatch the captured file URL once to the app. Re-enable a tap disabled by timeout and expose persistent failures in Settings. Keep the helper idle between events and never store keystrokes. Ordinary file opens need no helper permissions.

## Window and keyboard contract

- Center a fresh window at 92% of both dimensions of the originating screen’s visible frame, rounded to points. For an ordinary open use the screen containing the pointer. Respect the Dock, menu bar, and safe areas. Allow native movement and resizing. Fit the entire recorded grid uniformly inside 16 pt padding with centered letterboxing, a monospaced font, and backing-scale-aware glyph rendering. Preserve the recorded row and column counts as the window changes.
- Use a dark titlebar integrated with the canvas. Provide a mouse-accessible close X in both modes. In full screen put a close button in the top-left safe area that reveals on pointer approach or keyboard focus independently of the transport.
- F/f and Cyrillic А/а (U+0410/U+0430) toggle native full screen. Command or Option paired with Return or keypad Enter also toggles full screen. Accept Shift or Caps Lock for the letter variants. Consume the event once per physical press, including when the web view or slider has focus. Preserve the windowed frame, playback time, HUD placement, and play state across transitions.
- Escape has highest priority inside the player, including during scrubbing, an animation into full screen, or a pending seek. Close the entire player in one press, cancel outstanding work, and release its file. Handle it before WebKit, slider tracking, or AppKit’s default full-screen exit action. X uses the identical close action. Verify the window stays gone after any pending transition callback.
- Space toggles playback. At EOF Space or Replay restarts at zero. Playback completion, inactivity, app switching, clicks outside, and changes in Finder selection leave the window open. Command+W closes the active player window. Explicitly quitting the app or ending the OS session still terminates it.
- While paused or at EOF, drag to select terminal text in either direction. Double-click selects a word, triple-click selects a row, and Command+A selects the visible screen. Return, keypad Enter, Command+C, and the Copy menu action copy plain text with indentation and row breaks, omitting terminal padding. Briefly show “Copied!” after a successful copy. Preserve selection across window resizing and clear it on seek or playback.
- Open each recording in its own playback window. Opening the same file raises the existing window at its current time. Open supported files in the supplied order. Command+backtick cycles through player windows. Restore the launching app’s focus after the last preview closes if AsciiPlay still owns focus.

## Floating transport

Use a compact rounded system-material panel, initially bottom center with a 20 pt inset. In reading order show a grip, Play/Pause/Replay, elapsed time, continuous seek slider, total duration, and Hide. Use monospaced digits, m:ss or h:mm:ss as needed, and a stable width for both time labels. On narrow windows stack the slider below the buttons. The terminal keeps its size when the panel appears.

| Input | Result |
| --- | --- |
| Drag grip | Move freely inside the content safe area. Store the center as normalized coordinates and clamp the entire panel after a resize or display change. |
| Click or drag slider | Seek to the pointer time. Freeze the playback clock during tracking, show the target time immediately, coalesce seeks, and resume only if previously playing and released before EOF. |
| Wheel or two-finger scroll over transport | Scrub time. Right/up advances, left/down rewinds as indicated by AppKit’s delivered deltas. Use the dominant axis, 0.1 s per precise point or 1 s per discrete notch. Ignore momentum after release. Clamp to recording bounds. |
| Scroll over terminal | Leave playback time unchanged. The canvas always represents the recorded viewport. |
| Left / Right | Seek −5 / +5 seconds. Shift increases the step to 30 seconds. Home / End seek to start / final frame. |
| H or Hide | Explicitly hide the panel. H, View → Show Controls, or a small reveal tab on bottom-edge hover/focus brings it back. |
| Pointer inactivity | While playing, fade controls after 2 seconds. Pointer motion reveals auto-hidden controls. Explicit hiding persists through pointer motion. Keep visible during hover, dragging, keyboard focus, or pause unless explicitly hidden. |

Remember panel placement and explicit visibility across launches. Provide View → Reset Control Position. Expose the transport actions in menus, label all controls for VoiceOver, report slider value as elapsed of total, and offer keyboard repositioning with arrow keys on the focused grip (8 pt per press, taking precedence over seeking). Respect Reduce Motion and Reduce Transparency. Make the current terminal screen available as read-only accessible text without announcing every frame.

## Playback implementation

Use Swift/AppKit for document opening, lifecycle, shortcuts, windowing, and transport. Embed a local WKWebView for the terminal. Pin a reviewed beecast-player revision, bundle its JS/CSS and MIT notice, and reuse its VT emulator. Its published design already exposes embeddable assets. Build once and ship those assets with both host targets. Loading a recording must work offline without a CLI, generated HTML file, web server, or runtime download. [beecast source and crate layout](https://github.com/dkorolev/beecast)

Use one playback clock in the player, driven by monotonic elapsed time. Swift sends load, play, pause, seek, resize-viewport, and dispose commands. The adapter reports ready, buffering/index progress, position, duration, ended, and error with a session ID. Ignore messages from replaced sessions and stale seek generations. Update the native time label at most ten times per second. Draw at display cadence and batch all events due in a frame in file order. Apply pending writes before acknowledging a seek or EOF.

- Support asciicast v2 absolute event times and v3 cumulative deltas, including v3 comment lines. Honor recorded dimensions, supported themes, output, resize, and marker timing. Input events advance time without echoing secrets. Exit freezes the final screen. Use the last event time inclusive of input, markers, and exit for duration. Preserve recorded pauses. Validate fixtures against both format definitions. [v2](https://docs.asciinema.org/manual/asciicast/v2/) · [v3](https://docs.asciinema.org/manual/asciicast/v3/)
- Match continuous playback and seeking for cursor movement, erase operations, colors, alternate screen, split escape sequences, combining marks, and wide characters. Start by indexing progressively off the UI thread. Make the first frame playable before scanning the entire file. Show an em dash for unknown duration and disable absolute scrubbing until indexed.
- Build bounded seek checkpoints containing restorable emulator and parser state, dimensions, time, and next event offset. Restore the nearest preceding checkpoint and replay forward to the target. Keep checkpoint memory within 64 MiB by thinning checkpoints as needed. Treat all events at the target as applied. During fast slider movement only the latest requested result may repaint.
- Read only the opened file, stream bounded batches to the renderer as structured data, and cancel reads on close or replacement. Treat strings as terminal data. Disable navigation, network access, clipboard escapes, and external URL launches. Handle file denial, unsupported versions, invalid dimensions, and malformed events with a filename-specific inline error and line number when known. Keep the window dismissible. A valid header-only recording shows a blank grid and 0:00 / 0:00 with playback disabled.

## Acceptance and release

Use a Release build on a base M1 Mac with 8 GB RAM and local SSD as the reference. These are release targets to measure. For a 1 MiB, 80×24 recording with visible output at time zero, measure from Finder key-down to the first painted terminal glyph over 20 opens. Target p95 ≤800 ms with the app terminated and helper resident, ≤250 ms with the app resident. Report hardware, OS, fixture, and timings. For a 50 MiB, 30-minute recording, target indexed seek-to-paint p95 ≤100 ms over 100 random seeks and fewer than 1% of active frame intervals above 33 ms at 60 Hz. Record the indexing time separately.

| Verification | Pass condition |
| --- | --- |
| Fresh install on minimum and current supported macOS | Signed, notarized app opens via Finder. Verify Quick Look with helper off, exact mode with helper on, permission denial/revocation, and disabled login item after opting out. |
| Finder input ownership | A cast opens once on held Space. Renaming a file still inserts spaces. Test search, rapid selection, non-cast files, other apps, and an already-open Quick Look panel. |
| Window lifecycle | Test both keyboard layouts, Command and Option with both Enter keys, Escape and X while windowed, full-screen and mid-transition. End frame survives at least a minute, switching apps, and clicking outside. |
| Fidelity | Compare text grid, attributes, and cursor against linear playback at known times before, at, and after resize, alternate-screen, and equal-time events in v2 and v3 fixtures. |
| Controls | Scrub backward while paused and forward while playing, scroll to each boundary, hide and recover controls, move them near each corner, then resize and disconnect a display. |
| Failure and accessibility | Open malformed, empty, denied, and zero-duration files. Replace or close during indexing. Complete playback and seeking with keyboard and VoiceOver. Run with Reduce Motion and networking disabled. |
| Resource lifetime | Open and close the large fixture 20 times. Confirm file descriptors, worker tasks, clocks, and per-document web views are released. Confirm no sustained playback CPU after close. |

Deliver one installable app containing both the Quick Look extension and optional helper, reproducible build instructions with the pinned renderer revision, format fixtures, automated timing/seek tests, and the signed-build Finder verification results. The first release is a previewer for local files. Recording, annotation, and export are outside its scope.
