<h1 align="center">PikPak-DarkMode-Mac</h1>

<p align="center">
  <strong>Seamless Adaptive Dark Mode for PikPak on macOS</strong><br/>
  Pure Swift CLI with zero runtime dependencies — automatic system theme tracking, zero startup white flashes, and lossless media preservation.
</p>

<p align="center">
  <a href="https://github.com/passs0/PikPak-DarkMode-Mac/releases/latest"><img src="https://img.shields.io/github/v/release/passs0/PikPak-DarkMode-Mac?label=Latest%20Release&color=007AFF" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-13.0%2B%20%7C%20Apple%20Silicon%20%26%20Intel-black?logo=apple" alt="macOS 13.0+" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" /></a>
</p>

---

## What it does

- **System-Adaptive:** Follows your macOS Appearance setting in real time without restarting PikPak.
- **Zero White Flashes:** Injects instant dark background styles (`#181a1b`) into window chrome and initial HTML loading screens.
- **Media Preservation:** Preserves natural colors for videos, images, avatars, and thumbnails via embedded Dark Reader.
- **Pure Swift ASAR Patcher:** Patches `app.asar` directly in-memory, recalculates `ElectronAsarIntegrity` SHA-256 hashes in `Info.plist`, and re-signs `PikPak.app` — **no Python or Node.js required**.

## Install

Download **`patch-pikpak-darkmode`** from [Releases](https://github.com/passs0/PikPak-DarkMode-Mac/releases/latest) into `~/bin/` and run it (re-run anytime after PikPak auto-updates):

```zsh
mkdir -p ~/bin && curl -fsSL https://github.com/passs0/PikPak-DarkMode-Mac/releases/latest/download/patch-pikpak-darkmode -o ~/bin/patch-pikpak-darkmode && chmod +x ~/bin/patch-pikpak-darkmode
~/bin/patch-pikpak-darkmode --force --launch
```

Or build from source:

```zsh
git clone https://github.com/passs0/PikPak-DarkMode-Mac.git && cd PikPak-DarkMode-Mac
./scripts/build.sh
./build/patch-pikpak-darkmode --force --launch
```

| Flag | Description |
| :--- | :--- |
| `--launch`, `-l` | Automatically relaunch PikPak after patching finishes |
| `--force`, `-f` | Close any running PikPak process without prompting |
| `--app <path>` | Specify a custom path (defaults to `/Applications/PikPak.app`) |

## Restore Original App

```zsh
cp -X /Applications/PikPak.app/Contents/Resources/app.asar.original /Applications/PikPak.app/Contents/Resources/app.asar
cp -X /Applications/PikPak.app/Contents/Info.plist.original /Applications/PikPak.app/Contents/Info.plist
xattr -cr /Applications/PikPak.app && codesign --force --deep --sign - /Applications/PikPak.app
```

## Credits

Built with [Google Antigravity](https://antigravity.google) — 100% AI-written code and docs, steered and tested by hand.

## License

Released under the [MIT License](LICENSE). Powered by [Dark Reader](https://github.com/darkreader/darkreader). Not affiliated with PikPak.
