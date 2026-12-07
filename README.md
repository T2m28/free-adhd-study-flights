# Locked In Flight

Locked In Flight is a free focus timer for macOS. Pick two airports and your study session lasts as long as the simulated flight between them. You can follow the plane over Apple Maps, listen to the cabin, or leave the timer running while you work.

## Build and run

You need a Mac running macOS 14 or later and either Xcode or the Xcode Command Line Tools. The build has been tested with Swift 6.1 and the macOS 15.5 SDK.

```sh
git clone https://github.com/T2m28/free-adhd-study-flights.git
cd free-adhd-study-flights
./build.command
open "./Locked In Flight.app"
```

The script builds the app for your Mac’s architecture and signs it locally. All build resources are included in the repository. No API keys or package downloads are required.

## Take your first flight

The app’s interface is in German. These are the controls you need for a first session.

1. Choose **Abflug** (departure) and **Ziel** (destination). You can select airports on the globe or search by city, airport name, or IATA code. The route sets the flight time shown before takeoff.
2. Choose **Flug starten** (start flight), or press **Return**. Use **⇧⌘P** to pause or resume and the speaker control to adjust cabin sound.
3. Zoom out to see the route or follow the plane from above. For a passenger’s view, choose **Fensterblick** (window view, beta) and use the left and right arrow keys to look around.
4. Open **Flugbuch** (flight log) with **⌘L** to revisit past sessions and see which routes you have flown.

## Maps and privacy

Apple Maps is on by default. It loads maps and satellite imagery for the visible area from Apple, including in the beta window view. For offline use, turn off **Apple Karten online verwenden** in Settings. The app will use its bundled globe. The optional nearby-airport search uses macOS Location Services with your permission. See [Apple Maps & Privacy](https://www.apple.com/legal/privacy/data/en/apple-maps/) for details about Apple’s service.

Your flight log, timer state, and preferences are stored locally in macOS user defaults. Locked In Flight has no account system or backend.

## Run the tests

```sh
./build.command --test
```

The default suite checks flight progress, timer recovery, audio generation, and the offline globe using temporary test data. To also check that Apple Maps opens by default and that both maps can be selected, run `./build.command --test --apple-maps`. This lets MapKit request map data from Apple.

## Credits

- Airport and runway coordinates come from the public-domain [OurAirports datasets](https://ourairports.com/data/).
- The offline globe uses imagery from NASA Earth Observatory’s [Blue Marble: Next Generation](https://science.nasa.gov/earth/earth-observatory/blue-marble-next-generation/base-topography-bathymetry/).
- The cabin window frame was generated for this project. The app synthesizes its aircraft sounds on your Mac.
