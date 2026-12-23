# MacDirStat

See what is using space on your Mac. A native, open-source disk usage viewer inspired by
[WinDirStat](https://windirstat.net): a folder tree sorted by size, a list of file types, and a
treemap where every file is a block sized by the space it takes.

![MacDirStat window](docs/screenshot.png)

## Install

Download `MacDirStat.zip` from [Releases](https://github.com/smnadim21/MacDirStat/releases), unzip
it and move the app to Applications. It needs macOS 13 or later and runs on Apple silicon and Intel.

The app is not notarized by Apple, so macOS blocks the first launch. Try to open it once, then go to
**System Settings → Privacy & Security** and click **Open Anyway**.

Or build it yourself with the Xcode command line tools:

    git clone https://github.com/smnadim21/MacDirStat.git
    cd MacDirStat
    ./build.sh --install    # builds and copies to ~/Applications

## Use

- Scan your home folder, the whole disk or any folder.
- Click a block to find it in the tree; double-click to zoom one folder deeper.
- Click a file type to light up only that type; click it again to clear.
- Right-click for Reveal in Finder, Copy Path or Move to Trash, which always asks first.

There is also a text mode:

    MacDirStat.app/Contents/MacOS/MacDirStat --scan <folder>

## Good to know

- Sizes are space on disk, the same as `du`. Hard links count once. APFS clones count in full, so a
  total can exceed what deleting would free.
- Whole Disk skips other drives, snapshots and some system volumes, so it will not equal the "used"
  figure in System Settings.
- Without Full Disk Access some folders cannot be read. The footer says how many.
- Cloud-only files are never downloaded by a scan.

## Code

Swift and AppKit, with no dependencies and no Xcode project. `Sources/Scanner.swift` walks the disk,
`Sources/Treemap.swift` draws the map, and `Sources/main.swift` is the window.
`swift scripts/make_icon.swift` redraws the icon.

## Sponsor

Sponsored by [Drivers4Me](https://www.drivers4me.com).

## License

[MIT](LICENSE). MacDirStat is an independent project, not affiliated with WinDirStat.
