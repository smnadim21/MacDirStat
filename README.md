# MacDirStat

See what is using space on your Mac. A native, open-source disk usage viewer inspired by
[WinDirStat](https://windirstat.net): a folder tree sorted by size, a list of file types, and a
treemap where every file is a block sized by the space it takes.

![MacDirStat window](docs/screenshot.png)

## Install

### Homebrew

    brew tap smnadim21/macdirstat https://github.com/smnadim21/MacDirStat
    brew install smnadim21/macdirstat/macdirstat-cli

This builds the app on your Mac and gives you both the `macdirstat` command and the window
(`macdirstat open`). Update later with `brew upgrade macdirstat-cli`.

Use the full name above: `brew install macdirstat` installs a different, unrelated app that happens
to share the name.

### Download

Download `MacDirStat.zip` from [Releases](https://github.com/smnadim21/MacDirStat/releases), unzip
it and move the app to Applications. It needs macOS 13 or later and runs on Apple silicon and Intel.

The app is not notarized by Apple, so macOS blocks the first launch. Try to open it once, then go to
**System Settings → Privacy & Security** and click **Open Anyway**.

To use the command line with the downloaded app, link it into your path:

    sudo mkdir -p /usr/local/bin
    sudo ln -s /Applications/MacDirStat.app/Contents/MacOS/MacDirStat /usr/local/bin/macdirstat

### Build from source

You need the Xcode command line tools:

    git clone https://github.com/smnadim21/MacDirStat.git
    cd MacDirStat
    ./build.sh --install    # builds and copies to ~/Applications

## Use

- Scan your home folder, the whole disk or any folder.
- Click a block to find it in the tree; double-click to zoom one folder deeper.
- Click a file type to light up only that type; click it again to clear.
- Right-click for Reveal in Finder, Copy Path or Move to Trash, which always asks first.

## Command line

`macdirstat` gives you the same scan in the terminal. It only reads: no command deletes anything.

    macdirstat ~/Downloads                          # folders and files, largest first
    macdirstat tree ~/Library --depth 2 --min 1G    # two levels, 1 GB and up
    macdirstat files ~ --ext mp4,mov --top 20       # the 20 largest videos
    macdirstat types ~/Projects                     # space by file type
    macdirstat map ~ -o home.png --size 2560x1440   # save the treemap as a picture
    macdirstat open ~/Projects                      # open the folder in the app

Example output:

    $ macdirstat /usr/share --top 3
    /usr/share
    250.5 MB in 19,312 files

       68.3 MB   27.2%  ███░░░░░░░  tokenizer/
       45.5 MB   18.2%  ██░░░░░░░░  firmware/
       24.6 MB    9.8%  █░░░░░░░░░  vim/
      112.1 MB                      … 38 more

| Command | What it shows |
| --- | --- |
| `tree` | Folders and files sorted by size. Used when you give no command. |
| `files` | The largest files anywhere under the folder |
| `types` | Space used by each file type |
| `map` | Saves the treemap as a PNG |
| `open` | Opens the folder in the app window |

| Option | Applies to | Meaning |
| --- | --- | --- |
| `-d`, `--depth <n>` | `tree` | Levels to show (default 1) |
| `-n`, `--top <n>` | `tree`, `files`, `types` | Rows to show, per folder for `tree` (default 15, 0 for all) |
| `-m`, `--min <size>` | `tree`, `files`, `types` | Hide anything smaller, such as `500K`, `100M` or `1.5G` |
| `-e`, `--ext <types>` | `files` | Only these types, such as `mp4,mov` |
| `-o`, `--output <file>` | `map` | Where to save (default `macdirstat.png`) |
| `-s`, `--size <WxH>` | `map` | Size in pixels (default `1600x1000`) |
| `--json` | all but `open` | JSON output, with sizes in bytes |
| `--no-color` | `tree`, `types` | Plain text; automatic when piped or when `NO_COLOR` is set |

The folder defaults to the current one. To scan a folder that shares a name with a command, write
`./files`.

In scripts, use `--json`. The exit status is 0 for success, 1 if the folder could not be scanned or
the map could not be saved, and 2 for wrong usage.

    macdirstat files ~ --min 1G --top 0 --json | jq -r '.largest[].path'

## Good to know

- Sizes are space on disk, the same as `du`. Hard links count once. APFS clones count in full, so a
  total can exceed what deleting would free.
- Whole Disk skips other drives, snapshots and some system volumes, so it will not equal the "used"
  figure in System Settings.
- Without Full Disk Access some folders cannot be read. The footer says how many.
- Cloud-only files are never downloaded by a scan.

## Code

Swift and AppKit, with no dependencies and no Xcode project.

| File | Job |
| --- | --- |
| `Sources/Scanner.swift` | Walks the disk |
| `Sources/Treemap.swift` | Draws the map |
| `Sources/CLI.swift` | The `macdirstat` command |
| `Sources/main.swift` | The app window |
| `Formula/macdirstat-cli.rb` | The Homebrew formula |

Run `./build.sh && tests/cli.sh` to build and test. `swift scripts/make_icon.swift` redraws the icon.
Issues and pull requests are welcome.

## Sponsor

**[Drivers4Me](https://www.drivers4me.com)** sponsors MacDirStat.

Have a car but don't feel like driving? Drivers4Me connects you with verified, professional drivers
for your own car, in cities across India including Kolkata, Delhi, Bangalore, Mumbai and Hyderabad.
Use it for late-night drops, office commutes and outstation trips. Book instantly or schedule ahead,
see a fare estimate before you confirm, and track your driver live.

| | Android | iPhone |
| --- | --- | --- |
| **Book a driver** | [Google Play](https://play.google.com/store/apps/details?id=com.drivers4me) | [App Store](https://apps.apple.com/in/app/id1481211328) |
| **Drive with Drivers4Me** | [Google Play](https://play.google.com/store/apps/details?id=com.drivers4me.companion) | [App Store](https://apps.apple.com/in/app/id6760020419) |

## License

[MIT](LICENSE). MacDirStat is an independent project, not affiliated with WinDirStat.
