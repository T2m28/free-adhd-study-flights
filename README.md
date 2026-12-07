# Locked In Flight

Ein Fokus-Timer für macOS. Wähle auf der Karte Abflug und Ziel und klicke auf **Flug starten**. Das Flugzeug folgt der Route in Echtzeit. Du kannst pausieren, die Kabinengeräusche einstellen und deine Flüge mit **⌘L** im Flugbuch ansehen.

## Bauen und starten

Voraussetzung ist ein Mac mit macOS 14 oder neuer und installierten Apple Command Line Tools oder Xcode. Getestet mit Swift 6.1 und dem macOS-15.5-SDK. Die beiden Befehle bauen und öffnen die App im geklonten Projektordner.

```sh
./build.command
open "./Locked In Flight.app"
```

Das Skript baut die App für die Architektur deines Macs und signiert sie lokal. Quellcode, Flughafenverzeichnis, Globus und Fensterrahmen liegen im Repository. Der Build benötigt weder Paketdownloads noch API-Schlüssel.

Mit `./build.command --test` prüfst du Flugverlauf und Wiederherstellung, die offline berechnete Audioausgabe und den lokalen Globus. Die Tests laufen in einem temporären Verzeichnis mit eigenen Testdaten.

## Daten und Karten

Flugbuch, laufender Timer und Einstellungen werden auf dem Mac in den App-Einstellungen von macOS (`UserDefaults`) gespeichert. Die App braucht kein Konto und betreibt keinen Server. Der Quellordner enthält keine persönlichen Flugeinträge.

Standardmäßig zeigt die App den mitgelieferten Offline-Globus. Für detaillierte Karten und den Fensterblick (Beta) kannst du in den Einstellungen Apple Karten einschalten. Dann lädt MapKit Kartendaten für den sichtbaren Ausschnitt bei Apple. Die optionale Suche nach einem Flughafen in deiner Nähe nutzt nach deiner Freigabe die Ortungsdienste von macOS. [Apple Karten und Datenschutz](https://www.apple.com/legal/privacy/data/de/apple-maps/)

## Datenquellen

- Flughäfen und Start- und Landebahnen stammen aus den Public-Domain-Datensätzen von OurAirports. [OurAirports Open Data](https://ourairports.com/data/)
- Die Erdtextur des Offline-Globus stammt aus der Bildreihe *Blue Marble: Next Generation* des NASA Earth Observatory. [NASA Blue Marble](https://science.nasa.gov/earth/earth-observatory/blue-marble-next-generation/base-topography-bathymetry/)
- Der Fensterrahmen wurde für dieses Projekt generiert. Die Fluggeräusche werden auf dem Mac synthetisiert.

## Auf GitHub veröffentlichen

Lege ein leeres GitHub-Repository an. Setze dessen URL anstelle der Beispieladresse ein und führe die Befehle im lokalen Projektordner aus.

```sh
git remote add origin https://github.com/DEIN-NAME/DEIN-REPOSITORY.git
git push -u origin main
```
