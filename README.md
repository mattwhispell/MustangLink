# Mustang Link

Two small apps for a 2013 Mustang V6 with a Dynavin 8 head unit and a Hyper Tough HT500 OBD adapter.

| | Runs on | Does |
|---|---|---|
| [ios/](ios) **Mustang Link** | iPhone, iOS 26 or newer | Reads the car through the HT500: four gauges on the CarPlay Dashboard, and on the phone all sensors, trips, run timers, tires and trouble codes |
| [android/](android) **Winter Mode** | Dynavin 8 | A full-screen dashboard with the iPhone's data. And on a cold start: front and rear defrost, and the heat and fan you chose (HI and 7 unless you change them). Tells the iPhone what the climate system is doing |

The iPhone has the adapter to itself, so CarPlay and live data work at the same time. Only the head unit can see the
climate system, so Winter Mode sends its state to the iPhone over the Wi-Fi that wireless CarPlay uses. The iPhone
sends live data back the same way for the dashboard, and only reads from the car what a screen is showing.

The gauges are a Live Activity, which CarPlay shows without the special approval a full CarPlay app needs from Apple.

## Get the apps

- **iPhone:** on [codemagic.io](https://codemagic.io/apps), start the *iPhone app* workflow for MustangLink and download
  `MustangLink.ipa` when it's done.
- **Dynavin:** every push builds it on GitHub. Open **Actions**, pick the latest run and download `WinterMode.apk`.

## Set up the head unit

1. Uninstall the old MustangDash app, or it will fight over the climate buttons and the adapter.
2. In the head unit's Bluetooth settings, forget `OBDII`, so it stops calling the adapter.
3. Copy `WinterMode.apk` to a USB stick and open it on the head unit with the file manager.
4. Open Winter Mode, set the temperature limit and what to turn on, and try **Run now** with the engine running. Heat goes
   from 65 to 80 °F and then HI. A defrost without a tick is left as it is, not switched off.
5. To make it run by itself: head unit **Settings > Navigation**, choose Winter Mode as the navigation app and turn on
   starting it with the unit. It leaves the screen by itself 15 seconds after it's done.
   (Another Dynavin owner described this menu; the wording on yours may differ.) If the list in the app shows no
   "App opened" line after a start, the head unit didn't open it.

The right half of the **Winter** page lists what it did and when, also from earlier drives.

The other pages are the dashboard. They fill up once Mustang Link is started on an iPhone that uses wireless CarPlay with
this head unit. **CarPlay** at the bottom left switches back to CarPlay.

## Set up the iPhone

1. Install [Sideloadly](https://sideloadly.io) on a PC, connect the iPhone by USB, and open `MustangLink.ipa` in it.
   It signs the app with your Apple ID.
2. On the iPhone, trust your Apple ID in **Settings > General > VPN & Device Management** and turn on
   **Settings > Privacy & Security > Developer Mode**.
3. In the car with the ignition on, open Mustang Link and tap **Start**. Allow Bluetooth and location. Location is
   for GPS speed and heading, and keeps iOS from pausing the app; positions aren't stored or sent. Also allow the local
   network, which is how the climate state arrives from the head unit.
4. Open the CarPlay Dashboard (the split view with the map).
5. To make it start by itself: **Shortcuts > Automation > + > CarPlay > Connects**, choose *Run Immediately*, and add the
   action **Start Gauges**. Open the app by hand once before, so that it knows your adapter.

With a free Apple ID the app stops opening after 7 days. Sideloadly can refresh it automatically, or install it again;
your settings stay.

## Build it yourself

- Android: `cd android && ./gradlew testDebugUnitTest assembleDebug` (JDK 17 and the Android SDK).
- iPhone (needs a Mac): `cd ios && xcodegen generate`, then open the project. Tests: `swift test --package-path DashCore`.

## Good to know

- The adapter reads one sensor at a time, about 10 a second. So only what's on a screen is read: the dashboard page in front,
  else the CarPlay tile, plus the iPhone's own screen while the app is open. Trips and warnings can be kept running with
  **Record in the background** on the iPhone's Trips screen, at some cost in speed.
- Warnings (engine or transmission hot, not charging, low tire, low fuel, check engine light) also pop up in CarPlay.
- Climate and tire pressures always show the last known state and its time. The car only reports climate *changes*, and
  the tire sensors sleep until the car has been driven for a minute or so.
- The app reads trouble codes but can't clear them: the adapter's command for that isn't known.

How the hardware talks: [HT500 adapter](docs/ht500-protocol.md), [Dynavin climate control](docs/dynavin-climate.md).
