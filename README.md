<div align="center">

<img src="docs/logo.png" width="128" alt="BirdieBook logo">

# BirdieBook

**Print-ready yardage books for any golf course in the world.**

Mark up a course on satellite photos from the year you choose, plan your shots,<br>
drop in LiDAR data from your country's mapping agency,<br>
and get pages with carries, distances, elevation changes and green slopes.

[![Latest release](https://img.shields.io/github/v/release/FqvB/birdiebook?style=for-the-badge&label=Download&color=2e7d32)](https://github.com/FqvB/birdiebook/releases/latest)
![macOS 14 or later](https://img.shields.io/badge/macOS-14%2B-1c1c1e?style=for-the-badge&logo=apple&logoColor=white)
![SwiftUI](https://img.shields.io/badge/SwiftUI-f05138?style=for-the-badge&logo=swift&logoColor=white)

<img src="docs/screenshot.webp" width="900" alt="A hole in BirdieBook, with the planned shots and their distances on a satellite map">

</div>

## Install

1. Download `BirdieBook.dmg` from the [latest release](https://github.com/FqvB/birdiebook/releases/latest).
2. Open it and drag BirdieBook to **Applications**.
3. Open BirdieBook. The first time, macOS says it cannot check the app, because it is not registered with Apple. Press
   **Done**, open **System Settings → Privacy & Security**, scroll down and press **Open Anyway**.
4. If macOS asks whether it may use your Documents folder, allow it. Your courses are kept in `Documents/BirdieBook`.

BirdieBook then keeps itself up to date.

## Build

You need Apple's command line tools. To install them, run `xcode-select --install`.

```sh
git clone https://github.com/FqvB/birdiebook.git
cd birdiebook
swift run -c release
```

To build a normal app that opens without the terminal:

```sh
./build_app.sh
```

This makes `BirdieBook.app` in the same folder. An app you build yourself keeps its courses in the `courses` folder of
the code, so don't delete that folder. It does not update itself: run `git pull` and build it again.

To make the disk image for a release, run `./build_app.sh dmg`. This needs Xcode.

<div align="center">
<br>
<sub>Map data © <a href="https://www.openstreetmap.org/copyright">OpenStreetMap contributors</a>. Dated satellite photos from <a href="https://livingatlas.arcgis.com/wayback/">Esri World Imagery Wayback</a>. LAZ files are read with <a href="https://laszip.org">LASzip</a>. Map grids from the <a href="https://epsg.org">EPSG Dataset</a>.</sub>
</div>
