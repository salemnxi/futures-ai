# Futures AI for Windows

The Windows version lives in `windows/`. SwiftUI does not run on Windows, so the app is written again in TypeScript on Electron, with the same screens, rules and calculations as the Mac app in `Sources/`.

## Build and test

Node 24 or newer.

```
npm ci
npm run check       # types
npm test            # calculations and sources; takes a few minutes
npm start           # builds and opens the app
npm run render      # draws every screen to build/screens
npm run installer   # release/Futures-AI-Setup-<version>.exe
node scripts/test_app.mjs "<installed Futures AI.exe>"   # clicks through the real app
```

The installer can also be built on Linux with Wine. There, npm leaves out the Windows file of the key store: unpack `@napi-rs/keyring-win32-x64-msvc` (same version as `@napi-rs/keyring`) into `node_modules` first.

`.github/workflows/windows.yml` does all of this on a real Windows machine and keeps the installer and screenshots as an artifact.

## Parts

| Folder | What it does |
|---|---|
| `src/core` | Calculations, simulation and back test. No network, no files except back test input. |
| `src/services` | Data sources, news, local bridge, log, settings, keys. |
| `src/app` | Main process (windows, tray, notifications), engine process (runs the hub, so a busy market never freezes the window), and the windows in `ui`. |
| `src/cli.ts`, `src/mcp.ts` | `futures-cli.cmd` and `futures-mcp.cmd`, next to the installed app. |

Windows never see a key: a typed key goes straight to the engine process, which stores it in Windows Credential Manager. Times are whole microseconds, because a JavaScript number cannot hold nanoseconds exactly.

## Same numbers as the Mac app

`test/golden` holds the output of the Swift engine: 110 hours of simulated market (events, scenarios, alerts, logs and snapshots), six 10-day back tests, one back test report, and the exchange calendar at 2,517 moments. The tests run the TypeScript engine on the same input and compare every value.

The files came from the Swift sources at commit 020f789, built on Linux. One function was changed for that run: Foundation on Linux ignores the maximum number of decimals in `Fmt.number`, so it was replaced by a decimal, half-to-even rounding, which is what macOS does. After changing a calculation in Swift, make new files; otherwise the two versions drift apart without a failing test.

## Differences from the Mac app

- Closing the window keeps the app in the tray next to the clock. It says so the first time.
- Data is in `%APPDATA%\FuturesAI`; Chromium's cache is in `%LOCALAPPDATA%\FuturesAI`.
- The stability command `futures-cli soak` exists only on the Mac.
- The installer is not signed, so SmartScreen warns, and Smart App Control on some Windows 11 machines blocks it.
