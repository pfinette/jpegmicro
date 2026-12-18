# JPEGmicro

> I built JPEGmicro for my own use. It has no releases, no support and no roadmap. Fork it freely.

![JPEGmicro after shrinking a batch of photos](assets/screenshot.png)

JPEGmicro is a small macOS app that makes JPEGs smaller without making them look different. Drop photos or folders on the window, or press ⌘O (File, Add Photos) to choose them in a file dialog. Each photo is re-encoded with MozJPEG at the lowest quality that DSSIM, a perceptual image metric, still scores as visually identical to the original.

> **Warning: JPEGmicro overwrites your files.** The smaller file replaces the original in place, and the original goes to the Trash. Keep a backup of any photos you care about before you run it, and check the results before you empty the Trash.

## Install

JPEGmicro is build-only. There is no download, so you build it on your own Mac as [Build from source](#build-from-source) describes. It needs macOS 15 Sequoia or later and is built and tested on Apple Silicon. A copy you build yourself opens without a Gatekeeper warning.

## What it keeps

- EXIF (capture date, GPS, camera, orientation), XMP, IPTC and the ICC color profile
- Chroma subsampling of the original (4:2:0, 4:2:2, 4:4:4) and its JFIF pixel density
- Permissions, extended attributes (Finder tags) and the created and modified dates

## Rules

- Files JPEGmicro already processed carry a `JPEGmicro v1` comment marker and are skipped.
- A file is replaced only if the result is at least the minimum saving smaller (default 5%).
- CMYK JPEGs and multi-picture JPEGs (HDR gain maps) are skipped. HEIC, PNG and other formats are ignored.
- Hidden files and symlinks are ignored. Folders are searched recursively.
- The new file is written beside the original, verified, and only then swapped in. If anything fails, the original stays untouched.
- Quitting is safe at any moment. A file being swapped lands first; files still being analyzed are left as they were.

## Strictness

| Setting | Max DSSIM | Use |
|---|---|---|
| Strict | 0.0005 | Archival; smallest savings |
| Balanced | 0.0010 | Smaller savings; safe middle ground |
| Aggressive | 0.0020 | Default. Biggest savings; still hard to tell apart at 100% zoom |

Quality is searched between 40 and 95. The window sets Strictness with a three-way switch and the minimum saving with a knob (0 to 30%, default 5). Both are kept between launches. Clear empties the list once a batch is done.

## Command line

The app bundle includes a CLI that runs the same pipeline:

```sh
/Applications/Werkzeuge/JPEGmicro.app/Contents/MacOS/jpegmicro-cli --dry-run ~/Pictures/some-folder
```

| Option | Effect |
|---|---|
| `--strict`, `--balanced`, `--aggressive` | Strictness (default: aggressive) |
| `--min-saving <percent>` | Replace only if at least this much smaller (default: 5) |
| `--dry-run` | Report savings without touching files |
| `--serve` | Take jobs on stdin and print JSON events, as the app does |
| `-h`, `--help` | Show help |

Without `--dry-run`, the CLI replaces files and moves originals to the Trash, like the app.

## Build from source

Needs Rust (`rustup`) and the Xcode command-line tools with Swift 6 (`xcode-select --install`).

```sh
git clone https://github.com/pfinette/jpegmicro.git
cd jpegmicro
./bundle.sh            # builds target/bundle.noindex/JPEGmicro.app
./bundle.sh --install  # also copies it to /Applications/Werkzeuge
```

The first build compiles MozJPEG from C source and takes a few minutes. `bundle.sh` signs the app ad hoc, which is enough to run a copy you built yourself.

## Layout

| Path | Contents |
|---|---|
| `src/lib.rs` | Pipeline: decode, quality search, metadata copy, safe swap |
| `src/serve.rs` | The engine mode the app drives: jobs in, JSON events out |
| `src/bin/cli.rs` | CLI |
| `mac/` | The SwiftUI app |
| `bundle.sh` | Builds and signs the .app |
| `assets/icon.svg`, `assets/icon.png` | App icon source and its 1024 px render |
| `about.toml`, `about.hbs` | `cargo about` config that generates `THIRD_PARTY_LICENSES` |

## License

JPEGmicro's own source code is under the [MIT License](LICENSE). It is provided AS IS, without warranty of any kind. The author accepts no liability for any damage or data loss from using it.

### Third-party code

A build links [dssim-core](https://github.com/kornelski/dssim), which is licensed under the GNU Affero General Public License v3.0. A built `JPEGmicro.app` as a whole is therefore under AGPL-3.0. Its complete source code is this repository.

A build also includes MozJPEG. This software is based in part on the work of the Independent JPEG Group.

[THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES) lists every bundled dependency with its full license text. `bundle.sh` copies it into the app at `JPEGmicro.app/Contents/Resources/`. To regenerate it after changing dependencies:

```sh
cargo install cargo-about --locked --features cli
cargo about generate about.hbs -o THIRD_PARTY_LICENSES
```
