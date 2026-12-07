# Locked In Flight

Pick two airports and study for the length of the flight. Locked In Flight is a free focus timer for **macOS and Windows**. It simulates a flight in real time, from takeoff to landing. Follow the plane, set the cabin sound to a comfortable level, and revisit your sessions in a private flight log. Both editions are in English.

## Download

| Platform | Get the app | What you need |
| --- | --- | --- |
| Windows | [Windows app (.exe)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.1.0/Locked-In-Flight-Windows.exe) | Windows 10 or 11 with Microsoft Edge or Chrome. Open the file to launch the app in its own window. No installer or administrator access is required. |
| Windows, portable | [Portable edition (.zip)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.1.0/Locked-In-Flight-Portable.zip) | Extract the HTML file and open it in Edge or Chrome. It works offline without a server. Keep it in the same location and browser profile to retain your log. |
| macOS | [Mac app (.zip)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.1.0/Locked-In-Flight-macOS.zip) | macOS 14 or later, on Apple silicon or Intel. Extract the archive and move **Locked In Flight** to Applications. |

The Windows launcher is unsigned. The Mac app is ad-hoc signed and has not been notarized by Apple. Your operating system may flag these downloads. The [release page](https://github.com/T2m28/free-adhd-study-flights/releases/tag/v2.1.0) includes SHA-256 checksums. You can also build from source using the instructions below.

## A flight in pictures

![Windows flight deck with a transatlantic route on the globe, its flight time and cabin volume controls](docs/screenshots/windows-departure.jpg)

*Windows flight deck. Choose two airports and check the flight time before starting a session.*

| Choose a route on Mac | Follow a flight on Mac |
| --- | --- |
| [![Boston to London selected on the offline globe](docs/screenshots/mac-departure.jpg)](docs/screenshots/mac-departure.jpg) | [![A plane following the California coast from San Francisco toward Seattle](docs/screenshots/mac-in-flight.jpg)](docs/screenshots/mac-in-flight.jpg) |

The two Mac map screenshots show the optional offline globe. Apple Maps is the default when you first open the Mac app.

<details>
<summary>Inside the Mac flight log</summary>

![The flight log showing three example flights, focus time, distance and a session in progress](docs/screenshots/mac-flight-log.jpg)

</details>

## Take your first flight

1. **Pick a route.** Choose your departure airport and destination. Search by city, airport name, or IATA code, such as `SFO`. You will see the estimated session length before takeoff.
2. **Choose Start flight.** Set the cabin volume, follow the plane, or zoom out to see the route. Pause at any time and resume when you are ready.
3. **Open Flight log** after landing to see your session. On Mac, **⌘L** opens the log and **⇧⌘P** pauses or resumes a flight.

### Which map will I see?

- **macOS** uses Apple Maps by default. Choose a standard or satellite map, or zoom into the **Window view (beta)** and pan with the arrow keys. To use the bundled globe offline, turn off **Use Apple Maps online** in Settings.
- **Windows** includes a globe textured with NASA Earth imagery. Drag or use the arrow keys to rotate it, and use the zoom buttons to move closer. Airport search and the flight timer work offline. Apple Maps and the cabin window view are available in the Mac edition.

## Privacy and storage

There are no accounts or cloud flight logs. The Mac app stores the timer, log and preferences in macOS user defaults. Apple Maps requests imagery for the visible area from Apple. You can read [Apple Maps & Privacy](https://www.apple.com/legal/privacy/data/en/apple-maps/) for details.

On Windows the launcher keeps its browser profile under `%LOCALAPPDATA%\Locked In Flight`. The portable HTML file uses storage in the browser profile that opens it. Clearing that storage removes the log, and private browsing may discard it when the session closes. The editions do not sync. Nearby-airport search is optional and uses your system’s location service only when requested.

## Build from source

Clone the project before running the commands below.

```sh
git clone https://github.com/T2m28/free-adhd-study-flights.git
cd free-adhd-study-flights
```

**macOS.** Install Xcode or the Xcode Command Line Tools on macOS 14 or later. The build has been tested with Swift 6.1 and the macOS 15.5 SDK. It needs no package downloads or API keys.

```sh
./build.command
open "./Locked In Flight.app"
./build.command --test
```

Use `./build.command --universal` to build for both Intel and Apple silicon. The default tests cover flight progress, timer recovery, audio and the offline globe. Run `./build.command --test --apple-maps` to also test the default map and provider switching. MapKit may request map data during that test.

**Windows.** To generate the portable page, run the following from the project directory with Python 3 installed.

```powershell
python Windows/build.py --output-dir build/windows
Start-Process "./build/windows/Locked In Flight.html"
```

To build the executable on Windows, run `.\Packaging\Windows\Build.ps1` in PowerShell. It embeds the same HTML page using the Windows .NET Framework 4 compiler. Run `node Windows/test.cjs` to check flight geometry and timing. The [Windows workflow](.github/workflows/windows.yml) also launches the compiled executable and exercises the packaged interface in Microsoft Edge.

## Credits

- Airport and runway coordinates come from the public-domain [OurAirports datasets](https://ourairports.com/data/).
- The offline globe uses imagery from NASA Earth Observatory’s [Blue Marble: Next Generation](https://science.nasa.gov/earth/earth-observatory/blue-marble-next-generation/base-topography-bathymetry/).
- The Mac cabin window frame was generated for this project. Both editions synthesize aircraft sounds on your device.
