# Family tracking

Shares each radio's GPS position on a private channel and draws members and trails on a map. No server or internet is used for tracking.

**Status: written but never compiled, analysed, tested or run.** The environment it was written in had no Flutter SDK, no network for installing one, and no radio.

## Use
1. Add the same private channel on every member's radio.
2. Turn on GPS on each radio (Settings).
3. Open the channel, menu → Family map → Use for family tracking. Everyone should do this, including view-only members, or they see raw `ft:` messages and get notifications for them.
4. Turn on Share my location to publish. It is off by default.

## Message
`ft:-28.123456,153.456789,1798430400` as ordinary channel text. `ft:` marks it as a location. No protocol change. The time is the phone's clock when the radio was read.

## When a position is sent
- Each interval (default 5 min) the radio is read twice, at least 20 s apart, over BLE/USB/TCP only.
- It is sent if it is 25 m or more from the last position sent.
- Otherwise, and for the first send, the two readings must differ. After that first send, closer positions are sent every 30 min.
- No app-level resend. Send times are jittered by a few seconds.

While sharing, a radio GPS interval above 60 s is lowered to 60 s and stays there afterwards. This uses more radio battery. The map's status line shows the last position read from the radio.

## Firmware requirements
- A companion radio with GPS that reports the `gps` custom variable and position in SELF_INFO.
- No firmware changes.

## Limitations
- **No fix status.** The firmware reports no fix flag or fix time, and can return old or saved coordinates ([MeshCore #3398](https://github.com/meshcore-dev/MeshCore/issues/3398)). The two-reading check is a heuristic. A saved position that differs from the last one sent (for example after a radio reboot without a fix) is sent as current. A receiver that reports identical coordinates while still (static hold) is not re-announced until it moves. A GPS update interval longer than half the tracking interval can cause readings to look frozen. A jump between a saved position and a new fix during the 20 s gap publishes the new one.
- **Sender names are not authenticated.** Anyone with the channel key can post under any name. Two radios with the same name merge; a renamed radio starts a new trail.
- **History is shared with chat.** 1000 messages per channel. Five moving members at 5 min is about 1440 a day, so trails cover less than a day and older chat is dropped sooner. Clearing the chat clears trails.
- **Clear trails** hides earlier points on this phone; it does not delete messages.
- **Map tiles** need internet unless downloaded beforehand with the app's offline map cache.
- Other MeshCore apps show the raw `ft:` text.
- Family map strings are English in every locale.

## Android background
The app's existing `connectedDevice` foreground service (with its default wake lock) should keep the Dart timers running when minimised or locked. No manifest changes. **Not tested on a device.**
- Swiping the app away from recents is expected to stop tracking.
- The app does not connect to a radio by itself after a restart; tracking resumes once you connect.
- BLE drops use the existing auto-reconnect.
- Vendor battery savers may still stop it; exempt the app in battery settings.

## Build
Java 17 and a current stable Flutter (Dart 3.9.2+).

    flutter pub get
    flutter gen-l10n
    dart format .
    flutter analyze --fatal-infos --fatal-warnings
    flutter test
    flutter build apk --release

## Test plan
| Area | Test | Expected |
|---|---|---|
| Unit | `flutter test test/helpers/family_tracking_test.dart` | Pass |
| GPS | Share on, GPS off | "Radio GPS is off", nothing sent |
| GPS | Reboot radio indoors with a saved position | "No fresh GPS reading", nothing sent |
| GPS | Lose fix mid-walk | Sending stops |
| GPS | Stationary outdoors 1 h, note which GPS module | About one send per 30 min, or none with static hold |
| Publish | Walk 200 m | One message per interval |
| Publish | Disconnect, reconnect, restart app within an interval | No extra send |
| Publish | Family channel moved to another slot | Still sends to it |
| Publish | Channel min-hops resend enabled | Location sent once only |
| Chat | Receive locations and ordinary text | Only text in chat, preview, unread and notifications |
| Chat | Ordinary text arrives while map is showing | Badge on the chat button |
| Members | 3+ radios | Separate colours and trails, details on tap |
| Trails | Out-of-order and repeated delivery | One ordered trail per sender |
| Trails | 1 h limit, then Clear trails | Old points hidden |
| Trails | More than 200 channel messages, reopen | Older points still drawn |
| Map | Airplane mode with cached tiles | Map and markers draw |
| Android | Screen locked 1 h, moving | Count messages on a second phone |
| Android | Minimised overnight; battery saver on | Record gaps |
| Android | Out of BLE range and back | Tracking resumes |
| Other | Non-family channels, `m:` map markers | Unchanged |
