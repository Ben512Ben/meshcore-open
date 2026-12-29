# Family tracking

Shares each phone's GPS position on a private channel over the MeshCore radio and draws members and trails on a map. No server is used. Android only.

## Set up
1. Add the same private channel on every radio, and give each radio a different name.
2. Open the channel, menu → Family map → Use for family tracking. Do this on every phone, or it shows raw `ft:` messages.
3. Turn on Share my location and allow precise location, notifications and unrestricted battery use.

## Message
`ft:-28.123456,153.456789,1798430400` as ordinary channel text: latitude, longitude, Unix time.

## When a position is sent
- Only a phone fix under 60 s old and accurate to 50 m or better.
- Heard by a repeater: nothing more for the chosen interval, then when moved 25 m or every 30 min.
- Not heard: again every minute while moving. Standing still, five retries, then wait for movement or 30 min.
- Send now sends at once.

## Limitations
- Only a repeater counts as heard. Family in direct range may receive every retry.
- Sender names are not authenticated.
- History holds 1000 messages per channel, shared with chat. Retries fill it faster.
- Map areas are cached only as you view them. None of the offered styles allows bulk download. Uninstalling erases them.
- Distance to members needs your own position (sharing on, or a position you have sent).
- Swiping the app away is expected to stop tracking. It does not reconnect by itself after a restart.
- New on-screen text is English in every language.
- iOS, desktop and web sharing are not set up.

## Test plan
| Test | Expected |
|---|---|
| Share on, outdoors | A position within a minute |
| Repeater in range | "Heard by a repeater", then no send for the interval |
| No repeater, moving | One send a minute |
| No repeater, still | First send plus five retries, then stops |
| Screen locked 30 min while moving | Second phone keeps receiving |
| Bluetooth out and back | Sending resumes |
| Airplane mode (GPS on) after browsing the area | Map draws |
| Member silent 45 min | Grey marker with age |
