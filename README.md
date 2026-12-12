# AsciiPlay

AsciiPlay plays local asciinema recordings in a native macOS window. It supports asciicast v2 and v3 and runs offline on macOS 14 and later.

## Build and open

Install Xcode and make Python 3 available on your PATH. From the repo root run:

```sh
./build.sh
open -a "$PWD/build/AsciiPlay.app" "$PWD/Tests/v2.cast"
```

The universal bundle includes an arm64 and x86_64 app, a Quick Look extension, and a Finder login helper. The default build is ad hoc signed. For testing the Finder integration, build with a stable signing identity listed by `security find-identity -v -p codesigning`:

```sh
SIGN_IDENTITY='your signing identity' ./build.sh
```

For ongoing use, copy AsciiPlay.app to Applications and open that copy once so macOS can discover its document type and extension. Finder’s Open With menu can open a recording in the player. Finder Space opens the system Quick Look preview when the extension is enabled. To make Space open the standalone window, enable the helper in AsciiPlay → Settings and grant the helper Accessibility access. If macOS blocks starting the login item, enable it in System Settings → General → Login Items & Extensions. Finder views where selection cannot be resolved fall back to normal Finder behavior.

The standalone window supports Space to play or pause, F/А, Command+Enter, or Option+Enter for full screen, H to show or hide controls, Escape to close, and Left/Right to seek. Hold Shift to seek 30 seconds. Drag the transport by the grip beside Hide. When collapsed, drag the arrow along the window edge or click it to reopen the transport. Use the speed menu for playback from 0.25× to 4×. Scrub with the slider or scroll over the terminal. The last frame stays visible after the recording ends. Open multiple recordings to give each its own window. Use Command–backtick to cycle through them and Command–W to close the front window.

## Copy text from a recording

Pause or wait for the last frame, then drag across the terminal text and press **Enter** or **⌘C**. A brief **Copied!** message confirms the copy. Paste into another app with **⌘V**. Double-click a word, triple-click a row, or press **⌘A** to select the visible screen. Right-click the selection and choose **Copy** if Finder handles the keyboard shortcut in Quick Look. Seeking or resuming clears the highlight.

## Renderer

`Assets/vt.js` comes from [beecast revision 4d85a20](https://github.com/dkorolev/beecast/tree/4d85a20bf82631a7dac27a10be35f2a8944f5394/player). The bundled license and adaptations travel with both app targets. AsciiPlay shares the emulator and playback timeline between the standalone WebKit canvas and the native AppKit renderer inside Finder Quick Look. Scroll over either terminal or over its transport to scrub the recording.

## Verification

```sh
node Tests/timeline.test.js
xcrun swiftc -swift-version 5 Sources/{PlayerView,Recording,TerminalSelection}.swift Tests/Fullscreen.swift -o build/test-fullscreen
build/test-fullscreen
xcrun swiftc -swift-version 5 Sources/{Recording,TerminalSelection}.swift Tests/Smoke.swift -o build/smoke
build/smoke "$PWD/build/AsciiPlay.app"
xcrun swiftc -swift-version 5 -D QUICK_LOOK Sources/{Recording,NativeTerminal,TerminalSelection}.swift Tests/Smoke.swift -o build/native-smoke
build/native-smoke "$PWD/build/AsciiPlay.app"
xcrun swiftc -swift-version 5 Sources/{PlayerView,Recording,TerminalSelection}.swift Tests/Selection.swift -o build/test-selection
build/test-selection "$PWD/build/AsciiPlay.app"
xcrun swiftc -swift-version 5 -D QUICK_LOOK Sources/{PlayerView,Recording,NativeTerminal,TerminalSelection}.swift Tests/Selection.swift -o build/test-native-selection
build/test-native-selection "$PWD/build/AsciiPlay.app"
codesign --verify --deep --strict build/AsciiPlay.app
pluginkit -m -v -i org.asciiplay.app.preview
```

The timeline test compares checkpoint seeks with linear playback, including equal timestamps, hidden input, split escapes, and alternate-screen changes. The WebKit and native smoke tests load the bundled renderers and check duration, final screen content, and playback after a seek for both fixtures. The selection tests exercise mouse and keyboard input in both renderers and verify plain text on a private pasteboard.

The development build was tested on an Apple M3 Pro running macOS 26.6.2. The native WebKit tests and Quick Look extension registration passed. Finder key interception with user-granted permission, Quick Look rendering inside Finder, the full window and input matrix on macOS 14, and the reference M1 performance measurements are pending. Distribution requires a Developer ID Application signature and notarization.

See [SPEC.md](SPEC.md) for the product contract and acceptance matrix.

## License

AsciiPlay is distributed under the [MIT License](LICENSE). The bundled beecast emulator carries its [upstream MIT notice](Assets/LICENSE-beecast).
