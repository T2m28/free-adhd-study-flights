# Locked In Flight

Pick two airports and study for the length of the flight. Locked In Flight is a free focus timer for **macOS and Windows**. It simulates a flight in real time, from takeoff to landing. Follow the plane, set the cabin sound to a comfortable level, and revisit your sessions in a private flight log. Both editions are in English.

**Apple Maps is the only map provider** on Mac, Windows, and the [web flight deck](https://t2m28.github.io/free-adhd-study-flights/). The timer and flight log keep working if the map is unavailable.

## Download

| Platform | Get the app | What you need |
| --- | --- | --- |
| Windows | [Windows app (.exe)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.2.0/Locked-In-Flight-Windows.exe) | Windows 10 or 11 with Microsoft Edge or Chrome. Open the file to launch the app in its own window. No installer or administrator access is required. |
| Windows, portable | [Portable edition (.zip)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.2.0/Locked-In-Flight-Portable.zip) | Extract the HTML file and open it in Edge or Chrome. The timer and log also work offline. Apple Maps needs a connection. Keep it in the same location and browser profile to retain your log. |
| macOS | [Mac app (.zip)](https://github.com/T2m28/free-adhd-study-flights/releases/download/v2.2.0/Locked-In-Flight-macOS.zip) | macOS 14 or later, on Apple silicon or Intel. Extract the archive and move **Locked In Flight** to Applications. |

The Windows launcher is unsigned. The Mac app is ad-hoc signed and has not been notarized by Apple. Your operating system may flag these downloads. The [release page](https://github.com/T2m28/free-adhd-study-flights/releases/tag/v2.2.0) includes SHA-256 checksums. You can also build from source using the instructions below.

## A flight in pictures

![A study flight leaving Stuttgart with a moving aircraft, a visible trail, and streets and neighborhoods labeled by Apple Maps](docs/screenshots/mac-in-flight.jpg)

*The flight from Stuttgart to Innsbruck shortly after departure, captured in the Mac app.*

| Choose a route on Apple Maps | Revisit a flight |
| --- | --- |
| [![Apple Maps globe with the route from Boston to London](docs/screenshots/mac-departure.jpg)](docs/screenshots/mac-departure.jpg) | [![Mac flight log with focus time, distance and three example flights](docs/screenshots/mac-flight-log.jpg)](docs/screenshots/mac-flight-log.jpg) |

<details>
<summary>Airport search on Mac and flight history on Windows</summary>

![The Mac airport chooser showing example results](docs/screenshots/mac-airports.jpg)

![The Windows flight log with a saved test session from Boston to Paris](docs/screenshots/windows-flight-log.jpg)

</details>

## Take your first flight

1. **Pick a route.** Choose your departure airport and destination. Search by city, airport name, or IATA code, such as `SFO`. You will see the estimated session length before takeoff.
2. **Choose Start flight.** Set the cabin volume, follow the plane, or zoom out to see the route. Pause at any time and resume when you are ready.
3. **Open Flight log** after landing to see your session. On Mac, **⌘L** opens the log and **⇧⌘P** pauses or resumes a flight.

### Maps during a flight

On **macOS**, departure, flight tracking, the beta cabin window, and saved routes all use native Apple Maps. Choose the standard or satellite view, or zoom into the window and pan with the arrow keys. If Apple cannot load imagery, the timer keeps running and the app stays on Apple Maps.

On **Windows and the web**, the embedded map uses [MapKit JS](https://developer.apple.com/documentation/mapkitjs/). It needs internet access and an Apple-authorized browser token for the map’s website. If you see **Connect Apple Maps**, you can enter your own public MapKit JS token for `t2m28.github.io` in the map panel. You can also use **Open in Apple Maps** to see the selected location or current flight position on Apple’s website without a developer token. The cabin window is a Mac feature.

## Privacy and storage

There are no accounts or cloud flight logs. The Mac app stores the timer, log and preferences in macOS user defaults. Apple Maps requests imagery for the visible area from Apple. You can read [Apple Maps & Privacy](https://www.apple.com/legal/privacy/data/en/apple-maps/) for details.

On Windows the launcher keeps its browser profile under `%LOCALAPPDATA%\Locked In Flight`. The portable HTML file uses storage in the browser profile that opens it. Clearing that storage removes the log, and private browsing may discard it when the session closes. The installed Windows edition loads its map view from this project's HTTPS site on GitHub Pages so Apple can authorize the website domain. The local flight log stays in the launcher’s browser profile. The web edition saves its own log in the browser you use to open it. The editions do not sync. Nearby-airport search is optional and uses your system’s location service only when requested.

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

Use `./build.command --universal` to build for both Intel and Apple silicon. The tests cover flight progress, timer recovery, audio, and native Apple Maps for new and existing installations, including recovery from a map load failure. MapKit may request data from Apple during map tests.

**Windows.** To generate the portable page, run the following from the project directory with Python 3 installed.

```powershell
python Windows/build.py --output-dir build/windows
Start-Process "./build/windows/Locked In Flight.html"
```

To build the executable on Windows, run `.\Packaging\Windows\Build.ps1` in PowerShell. It embeds the same HTML page using the Windows .NET Framework 4 compiler. Run `node Windows/test.cjs` to check flight geometry and timing. The [Windows workflow](.github/workflows/windows.yml) also launches the compiled executable and exercises the packaged interface in Microsoft Edge.

### Configure Apple Maps for a web deployment

The native Mac app needs no browser token. For the hosted web and Windows maps, create a **MapKit JS** token in your Apple Developer account and restrict it to the domain serving the map. This repository’s published map uses `t2m28.github.io`. [Apple’s token instructions](https://developer.apple.com/documentation/mapkitjs/creating-a-maps-token) describe the token type and domain restriction.

1. Save the **public browser token** as the GitHub Actions repository variable `MAPKIT_JS_TOKEN`. Never enter an Apple signing key, a `.p8` file, or your Apple account password.
2. Run [Publish Apple Maps flight deck](https://github.com/T2m28/free-adhd-study-flights/actions/workflows/apple-maps.yml) on `main`. This updates the hosted map for existing Windows downloads as well. If you rotate the token, repeat this step.
3. For your own deployment, serve the generated page over HTTPS on a domain that your token authorizes. Run `python Windows/build.py --help` for the hosted map URL and build options.

## Credits

- Airport and runway coordinates come from the public-domain [OurAirports datasets](https://ourairports.com/data/).
- Map imagery is provided by Apple Maps.
- The Mac cabin window frame was generated for this project. Both editions synthesize aircraft sounds on your device.
