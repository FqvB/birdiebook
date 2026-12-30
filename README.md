<img src="docs/logo.png" width="128" alt="BirdieBook logo">

# BirdieBook

A Mac app for making yardage books for golf tournaments, for any course in the world. You mark up a course on a
satellite map, and BirdieBook makes print-ready pages with carries, distances, elevation changes and green slopes.

![A hole page and its green page on one A4 sheet](docs/sample-sheet.png)

## Install

You need macOS 14 or later. The map needs an internet connection.

1. Download `BirdieBook.dmg` from the [latest release](https://github.com/FqvB/birdiebook/releases/latest).
2. Open it and drag BirdieBook to Applications.
3. Open BirdieBook. The first time, macOS says it cannot check the app, because it is not registered with Apple. Press
   **Done**, open **System Settings → Privacy & Security**, scroll down and press **Open Anyway**.
4. If macOS asks whether it may use your Documents folder, allow it. Your courses are kept in `Documents/BirdieBook`.

## Updates

From version 1.3, BirdieBook looks for a new version on GitHub each time it opens. It downloads and checks the new version,
then asks whether to restart now. Otherwise it is installed when you quit. Your courses are kept. macOS may ask again whether
BirdieBook may use your Documents folder.

To turn this off or to check yourself, open the settings with the gear or **⌘,**. If an update cannot be installed, the
settings say why, and you can download it as described above.

An app you built yourself does not update itself. Get the new code with `git pull` and build it again.

## Build it yourself

You need Apple's command line tools. To install them, run `xcode-select --install`.

```sh
git clone https://github.com/FqvB/birdiebook.git
cd birdiebook
swift run -c release
```

Always run it from the `birdiebook` folder, because your courses are kept there. The first start takes longer while
the app is built.

### As a normal app

To open BirdieBook without the terminal, build it once:

```sh
./build_app.sh
```

This makes `BirdieBook.app` in the same folder. Double-click it, or drag it to Applications first. If macOS asks whether
it may use your Documents folder, allow it, or it cannot read your courses.

The app still uses the courses in the `birdiebook` folder, so keep that folder. Run `./build_app.sh` again after
updating the code or moving the folder.

To make the disk image for a release, run `./build_app.sh dmg`. This needs Xcode.

## Quick start

1. Open the course menu at the top left and choose **New course…**
2. Type the full course name, such as `Royal Melbourne Golf Club`, choose 9 or 18 holes and press **Create**.
3. BirdieBook finds the course and imports what OpenStreetMap has. Check that the place it names is the right one.
4. Go through each hole: set your tee, check the green outline, add missing bunkers, then add targets and notes.
5. Add elevation data if you want green pages. See [Elevation data](#elevation-data).
6. Press **Tournament book** or **Course book** to make the PDFs.

## Mark up a hole

Choose a hole on the left, then a tool above the map. These tools are always there, for planning how to play the hole:

| Tool | What to do |
|---|---|
| Select | Click a shot, target or measurement to select it |
| My tee | Click where you tee off. You can also drag the yellow marker |
| Target | Click a spot, such as a layup, then type its name on the left |
| Shots | Click where each shot lands, starting with the tee shot |
| Measure | Click two points to measure between them, as often as you like. Press Return when you are done |

To change the course itself, turn on **Edit course** above the map. Turn it off again when you are done, so that nothing on
the course is moved by accident. A new course starts with it on. It adds these tools, and **Select** then picks the shapes
of the course instead of your shots:

| Tool | What to do |
|---|---|
| Centreline | Click from the tee to the middle of the green, with a point at each bend |
| Green, Bunker, Water | Click once inside it, and the edge is found by colour |
| Tee box | Click around the edge and press Return, for as many tee boxes as you like. Press Return again when you are done |
| Fairway, Woods | Click around the edge |
| Tree | Set the size, then click each tree. The tool stays on until you press Return |

Press **Return** to finish a line or an outline. A hole has one centreline and one green, so drawing a new one
replaces the old one.

**To outline a bunker, green or water by colour:**

1. Choose the tool (**B** for a bunker) and click once inside the shape.
2. Move the **Tolerance** slider until the line follows the edge. Do this before moving points, because it draws the line again.
3. Press **Return**. You can zoom in and drag single points before or after that.

It works best on bunkers. A green often blends into the grass around it, and shade or trees hide the edge, so check those.
Click another place if the first one gives a poor outline. To click around the edge yourself, turn off
**Find edge by colour** above the map.

**To measure:** press **M** and click two points. To change a measurement, select its line and drag an end. To remove it,
select it and press **Delete**. Measurements are flat distances and are also printed on the hole page.

The map shows the approximate length and width of the green beside it, seen from where you approach.

**To plan your shots:** set your tee, press **S** and click where each shot lands. Every shot is saved at once. To add more
later, press **S** again and carry on from the last one. **Delete** takes back the last shot. Drag a landing point or your
tee at any time to try something else. The distances follow the cursor.

**To plan another way to play the hole,** such as going for a par 5 in two or laying up, make another option. You can have
up to four, each with its own colour, letter and line pattern. Type a name for it, such as `On in 2`.

- **Same first shot, then different:** click the landing spot where the options split, then click where the new one lands
  next. The shots they share become one white line marked `AB`, and dragging a shared spot moves it for both.
- **Different from the tee:** choose **Add option**, then **From the tee**.

**Add option** also lists every shot you can branch off after. Press a letter to go back to that option.

**To add trees:** turn on **Edit course**, press **T**, set the size with the slider and click each one, or use **Woods** for a dense group. New courses get the trees that
OpenStreetMap has. For a course without any, choose **Add trees from OpenStreetMap** in the course menu. It often has
only a few. Everything you don't mark is drawn as rough.

The slider changes the tree you just added, and sets the size of the next ones. To change another tree, use **Select** and
click it first.

**To correct a shape,** turn on **Edit course** and select it, then:

- drag a white point to move it
- drag a side to add a point there and pull it into place
- hold **Shift** and click a point to delete it

This also works on a shape you are still drawing.

| Key | Action |
|---|---|
| B | Start a bunker, in course editing |
| M | Start measuring |
| T | Start adding trees, in course editing |
| S | Add shots |
| Return | Finish the shape |
| Escape | Cancel the shape |
| Delete | Delete the selected shape, the last shot, or the last step while drawing |
| ⌘Z | Undo |
| ⇧⌘Z | Redo |
| ⌘, | Open the settings |

If a key does nothing, you are probably still typing in the notes. Click the map first.

Everything is saved as you work, and is there to edit the next time you open the app. It is kept in
`course.json` in the [course's folder](#your-files). Copy that folder somewhere safe as a backup.

## Share a course

To give a course to someone else or move it to another Mac, open the course menu at the top left and choose
**Export course…**. It is saved as one `.birdiebook` file. To open one, choose **Import course…**.

Both ask whether to include what belongs to the player: shots, targets, measurements, notes and tees. Leave that out to
share only the map of the course. The tee then goes back to the start of the centreline.

Importing always makes a new course and never changes one you have. If the name is taken, it gets a number. Elevation data
is too large for the file, so [add it](#elevation-data) again, or copy `terrain.bin`, `terrain.hdr` and
`terrain_credit.txt` from the other [course folder](#your-files) and open the course again.

## Read the pages

The gear next to the export buttons opens the settings. The first three change the printed pages, and each course remembers
its own choice.

- **Satellite images** puts an Apple Maps photo behind the drawing, with your shapes as white outlines. It needs an internet
  connection, and a book takes about 15 seconds to export. The photos are Apple's, so keep these books for your own use.
- **Compass** prints a compass. The long point and the **N** show north.
- **My measurements** prints your measurements on the hole pages.

**Hole page**

- **Names and distances on the drawing** are never on top of a fairway, green, bunker, water or tree. If there is no room right
  beside what they belong to, a thin line leads to it.
- **Shots** lists each shot in your plan. With several options, each has its colour and letter, also on the drawing. Shots they share are one plain line:
  - **Distance** is how far it is on the map.
  - **Necessary flat** is how far the shot would have to carry on flat ground. It adds 1 m for every metre the landing spot
    is higher than the start, and takes off 1 m for every metre it is lower. This is a common rule of thumb. It does not
    include wind, temperature, altitude or roll. It shows "–" without elevation data.
  - **Clear B1** is the carry you need to get over a hazard on that line. **Lands in B1** means the shot ends in it.
- **Length** runs from your tee along the centreline.
- **Carry** is the straight-line distance from your tee to the front and far edge of each hazard. Past a dogleg it is
  shorter than the distance you would play. Water beside the hole gives a wide range.
- **Green** gives the distance from each target to the front, middle and back of the green.
- **Green size** is the approximate length and width of the green, seen from where you approach.
- **Elevation change** is positive when the green is higher.

The colours are pale green for fairway, mid green for rough, bright green for the green, dark green for trees, sand for
bunkers and blue for water. Single trees are drawn in the size you set, or 6 m wide if you set none.

**Green page**

- The direction you approach from is at the bottom of the page.
- Colours show the slope in percent, and arrows point downhill. No arrow means the slope is under 0.5 %.
- Contours are 10 cm apart, with a heavier line every 50 cm.
- The blue grid is for pin positions, with a line every 5 m. The numbers on the left are metres from the front of the
  green, and those below are metres left (L) and right (R) of its middle.
- H and L are the highest and lowest points inside the outline.
- The scale is always 1:480. A green too large for the page is cut off, never shrunk.

If steep red ground shows inside the outline, the outline is probably too big. Correct it on the map, because it also
changes the depth, the width, and H and L.

## Elevation data

Green pages and elevation changes need detailed ground heights, usually from a national LiDAR survey. Look for a
**terrain model** (DTM), not a surface model, as GeoTIFF with heights in metres. A 50 cm or 1 m grid works best.
Without this data the pages say "No terrain data" and everything else still works.

1. Install GDAL once with `brew install gdal`. If Homebrew reports a conflict, install it inside this folder instead:

   ```sh
   brew install micromamba
   micromamba create -p ./.gdal -c conda-forge gdal
   ```

2. Put the `.tif` files in the course's `tiles` folder, such as `courses/My Course/tiles`. Create it if needed.
3. Run the script with the course folder and the name to credit for the data:

   ```sh
   ./prepare_terrain.sh "courses/My Course" "Direção-Geral do Território (DGT)"
   ```

4. Restart BirdieBook.

The script comes with the code, not the downloaded app: get it with `git clone` as under
[Build it yourself](#build-it-yourself), and give it a folder such as `~/Documents/BirdieBook/"My Course"`.

If only some greens say "No terrain data", a tile is missing. Add it and run the script again.

## Make and print the books

| Book | Contents |
|---|---|
| Tournament book | Each hole page facing its green page |
| Course book | Hole pages only, with no slopes or contours. Elevation changes are included |

Each button makes two PDFs in the course's `exports` folder:

- the book itself, with pages of 4.25 × 7 inches
- an A4 version with two pages per sheet, cut marks and a check line

**To print the A4 version:**

1. Print one sheet single-sided at **100 %** or "actual size". Do not use "fit to page".
2. Measure the check line. It must be exactly 50 mm. If it isn't, change the print scale and try again.
3. Print the rest and cut along the marks.

Check with the organisers which book the rules of your competition allow.

To export the books of every course without opening the app, run `swift run -c release BirdieBook --export`.

## Your files

Each course is a folder. The downloaded app keeps them in `Documents/BirdieBook`, and an app you built yourself keeps
them in `courses` in the `birdiebook` folder. To switch, move the course folders from one place to the other.

| File | Contents |
|---|---|
| `course.json` | Your shapes, tees, targets, measurements and notes. Back this up |
| `tiles` | The elevation files you downloaded |
| `terrain.bin`, `terrain.hdr`, `terrain_credit.txt` | Made by `prepare_terrain.sh` |
| `exports` | Your PDFs |

These stay on your Mac and are not added to git. To delete a course, quit BirdieBook and delete its folder.

## If something goes wrong

- **The wrong place was found.** Move the map to the right place, open the course menu and choose
  **Import from OpenStreetMap**. This works only while the course is empty. If shapes were already imported, delete the
  course folder and create the course again.
- **Holes are missing or mixed up.** OpenStreetMap is incomplete for some courses. At clubs with several courses, holes
  from different ones can be mixed, so check each hole and redraw what is wrong.
- **"OpenStreetMap is busy".** Wait a minute, then choose **Import from OpenStreetMap** in the course menu.
- **The course could not be loaded.** `course.json` is damaged. BirdieBook leaves it alone and saves nothing until you
  repair the file or restore a backup.

## Data

Map data © OpenStreetMap contributors, available under the [Open Database License](https://www.openstreetmap.org/copyright).
Terrain data in the sample page: Direção-Geral do Território (DGT).
