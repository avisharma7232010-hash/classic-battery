# Classic Battery

A menu bar app for macOS 27 that brings back the battery icon from macOS 11–26: the percentage,
then a horizontal battery whose fill shows the charge.

![Classic Battery in a macOS 27 menu bar](docs/live-menu-bar.png)

## Download

1. Download **Classic-Battery.zip** from the [latest release](../../releases/latest) and unzip it.
2. Move **Classic Battery.app** to your Applications folder and open it.
3. The app isn't notarized by Apple, so the first time macOS says it can't verify the developer.
   Click **Done**, then go to **System Settings › Privacy & Security**, scroll down and click
   **Open Anyway** next to Classic Battery. Alternatively, run this once in Terminal:

   ```bash
   xattr -dr com.apple.quarantine "/Applications/Classic Battery.app"
   ```

Or build it yourself from source, as below.

## Build and run

You need the Xcode command line tools (`xcode-select --install`).


```bash
./build.sh
open "build/Classic Battery.app"
```

To copy it to `~/Applications` and launch it from there:

```bash
./build.sh install
```

Then, from the battery menu, choose **Classic Battery › Open at Login**.

To remove the macOS 27 battery icon, go to **System Settings › Control Center** (or **Menu Bar**), find
**Battery** and turn off **Show in Menu Bar**. The menu item **Classic Battery › Hide the macOS 27
Battery Icon…** opens that page for you. To move the classic icon, hold ⌘ and drag it.

Requires macOS 14 or later. Builds a universal app (Apple silicon and Intel) with the command line
tools; no Xcode project.

## What it shows

| State | Icon |
| --- | --- |
| On battery | Fill shows the charge |
| Charging | Lightning bolt cut into the fill |
| Power adapter connected, not charging (full, on hold, at the charge limit) | Plug |
| Low battery | Red fill |
| Low Power Mode | Yellow fill (wins over red, as in macOS) |
| Battery failure | Warning triangle |
| No battery | ✕ |

- **Red** turns on at the same point as macOS: IOKit's early low-battery warning (about 20 minutes
  of runtime left), and only while on battery.
- The bolt, plug, cap, warning and ✕ are Apple's own artwork, read at runtime from Control Center
  on your Mac. If a later macOS removes them, SF Symbols stand in.
- The rest was measured from a macOS 26 screenshot:
  - a 23 × 12 pt body with a 1 pt outline at 45% opacity and 3.5 pt corners
  - a 1 pt gap, then the fill, which has 1.5 pt corners and snaps to whole pixels
  - the cap, 1 pt to the right of the body
  - 11 pt SF text, 4 pt before the battery
- The icon is a template image, so macOS tints it like its other menu bar icons. Only the red or
  yellow fill is drawn in colour, as a layer on top.

The menu follows Control Center's battery menu in macOS 27, in its wording and its look:
- **Battery** header with the percentage
- **Power Source**
- the charging line: time until full, **Fully Charged**, **Charging On Hold** or **Battery Is Not
  Charging**
- **Service Recommended**, when macOS reports it
- **Energy Mode**, with Control Center's round **Low Power** toggle: grey when off, yellow when on
- **Using Significant Energy**, each app with its icon
- **Battery Settings…**

The toggle and the app rows are views that Classic Battery draws itself (`Sources/MenuViews.swift`):
an icon set on an ordinary menu item doesn't show up in this menu on macOS 27. Their measurements
come from Control Center: a 26 pt circle holding the `battery.25percent` symbol, the title 8 pt to its
right, 16 pt app icons in the same column, and the menu's own highlight (accent colour, inset 5 pt,
continuous corners of 7 pt).

App options sit in a **Classic Battery** submenu: Show Percentage, Open at Login, Quit.

## Things to know

- **Low Power Mode** can only be changed by an administrator (`pmset lowpowermode`). The first time
  you use the switch, Classic Battery offers to add a permission rule
  (`/etc/sudoers.d/classic-battery`). The rule lets your account run only that command without a
  password, so you enter your password once. **Classic Battery › Remove Low Power Mode Permission…**
  takes it away again. Choose **Just This Time** instead if you'd rather be asked every time.
- **Using Significant Energy** asks macOS for the same list Control Center shows: the top 5 apps by
  Energy Impact (as in Activity Monitor's Energy tab) over the last 2 minutes, averaging at least
  500. It uses a private system function; if a future macOS removes it, Classic Battery falls back
  to an estimate (apps that averaged at least 15% of a CPU core over the last 2 minutes).

## Previewing states

You can look at any state without draining the battery:

```bash
open "build/Classic Battery.app" --args --demo low:12
```

Kinds: `battery`, `charging`, `plugged`, `low`, `lowpower`, `failed`, `none`. Join them with `+` and
add a percentage after `:`, for example `lowpower+charging:35` or `plugged:100`.

To check the menu, `--open-menu` opens it for a few seconds after launch; add a number of seconds to
keep it open longer. `--demo-apps` lists a few open apps under **Using Significant Energy**. Use
`open -n` if Classic Battery is already running, or macOS brings up the running copy instead:

```bash
open -n "build/Classic Battery.app" --args --demo lowpower:50 --demo-apps --open-menu 30
```

To draw every state of the icon into one image:

```bash
"build/Classic Battery.app/Contents/MacOS/ClassicBattery" --render-preview ~/Desktop
```

That writes `preview.png`, which shows every state on a light and a dark menu bar.

## Files

- `Sources/BatteryGlyph.swift`: geometry, Apple's artwork, drawing, and the red/yellow layer
- `Sources/BatteryMonitor.swift`: reads IOKit power sources, the low-battery warning and Low Power
  Mode; also holds the `--demo` states
- `Sources/StatusItemController.swift`: the menu bar item and its menu
- `Sources/MenuViews.swift`: the menu's header, round Low Power toggle and app rows
- `Sources/LowPowerMode.swift`: the Low Power Mode switch and its one-time permission
- `Sources/EnergyUsageSampler.swift`: the "Using Significant Energy" list
- `Sources/PreviewRenderer.swift`: `--render-preview`
- `build.sh`: build, sign ad hoc, optionally install
- `docs/live-menu-bar.png`: the icon in a real macOS 27 menu bar (low battery, Low Power Mode, charging,
  plugged in)
- `docs/all-states.png`: the `--render-preview` sheet
