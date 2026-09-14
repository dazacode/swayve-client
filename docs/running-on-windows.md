# Running Swayve on Windows (development build)

For a signed/packaged release `.exe`, see
[BUILDING.md](../BUILDING.md#windows--exe) — this note is the shorter path to
just running the app from source, specifically to test connecting to another
computer's library (the `codex-macos` branch's desktop-to-desktop feature).

## One-time setup

1. Install [Flutter](https://docs.flutter.dev/get-started/install/windows)
   and make sure `flutter doctor` passes.
2. Install **Visual Studio 2022 Build Tools** with the "Desktop development
   with C++" workload — required even for `flutter run`, not just a release
   build (this project compiles SQLite from source via Dart's native-assets
   hooks).
3. Enable Windows desktop support once:
   ```powershell
   flutter config --enable-windows-desktop
   ```

## Get the code and run it

```powershell
git clone https://github.com/dazacode/swayve-client.git
cd swayve-client
git checkout codex-macos
flutter pub get

# Optional, only needed to test "Share outside this Wi‑Fi" from this PC:
tool\fetch_cloudflared.ps1

flutter run -d windows
```

Already have it cloned? Just:

```powershell
cd swayve-client
git fetch origin
git checkout codex-macos
git pull
flutter pub get
flutter run -d windows
```

## Connecting to this Mac's library

On the Mac, open **Sync**. Either:

- **Same Wi‑Fi**: choose **Pair phone** on the Mac to get a 6‑character code
  and its LAN address (shown under Advanced), or
- **Off that Wi‑Fi**: turn on **Share outside this Wi‑Fi** on the Mac first,
  then choose **Pair phone** for the code — the address to use is the
  `https://…trycloudflare.com` link shown under "Share outside this Wi‑Fi".

Then on Windows, in Swayve go to **Sync → Connect to Another Computer** and
enter:
- **Address** — the LAN IP (e.g. `192.168.1.20`), or paste the whole
  `https://…trycloudflare.com` link directly (Port is ignored for a pasted
  link)
- **Pairing code** — the 6‑character code from the Mac's Pair phone screen

Hit **Connect**. It should show up under "Libraries you're connected to" on
the Mac's own Sync screen too, and you can Disconnect from either side.

**Note:** a `trycloudflare.com` link is temporary — it changes every time
"Share outside this Wi‑Fi" is turned off and back on on the Mac, so if you
reconnect from off-network later, grab a fresh link and a fresh pairing code
rather than reusing today's.
