# Climate control on the Dynavin 8

The head unit is a MediaTek 8227L on Android 8.1 (API 27) without Bluetooth LE. A system service, `dynavinos`
(`android.dynavin.IDynavinOsManager`), owns the serial link to the CAN box behind the radio.

- `RPC_RequestMcuInfoChangedListener(listener, package)` delivers every message as a `McuOriginalInfo`.
- `RPC_SendInfo(McuOriginalInfo)` sends one.

Type 2 messages come from the car, type 1 from the head unit. All values are little-endian.

## Received

| Id | Message | Used bytes |
|---|---|---|
| `0x00010` | Heartbeat, every ~2 s | byte 1 bit `0x01` = ignition (ACC) on |
| `0x58800` | Outside temperature | bytes 2-3, 0.1 °F. Possibly only sent when it changes |
| `0x58500` | Climate status, after every change | byte 0 bit `0x80` = A/C on. Byte 2 bits 4-5 = 2: front defrost on. Byte 3: high nibble = fan 0-7, bit `0x08` = rear defrost on, bit `0x02` = recirculation. The vent direction isn't decoded. Bytes 6-7 = set temperature, 0.1 °F; HI = 4090 |

## Sent

`0x50700`, payload `<button> 01` = one press of that button. The car usually answers with a climate status in
~0.2 s. Reports from the previous button can still arrive after a press, and the rear defrost seems to be reported late
(in the car, a second press sent too early switched it off again). So the app waits for the value it changed, not for
the next message.

| Button | |
|---|---|
| `0x21` | Front defrost (toggle) |
| `0x22` | Rear defrost (toggle) |
| `0x51`, `0x52` | Temperature up, down one step |
| `0x41`, `0x42` | Fan up, down one step |

These worked in the car. The app refuses to send anything else.

## Sharing with the iPhone

Winter Mode listens on TCP port 8613 and sends one line of JSON on connect, after every change and every 5 seconds:
`{"climate":{"ac":…,"recirculation":…,"fan":…,"setF":…,"frontDefrost":…,"rearDefrost":…},"age":seconds}`, or
`{"climate":null}`. While the dashboard is in front, `"watching":{"page":…,"ids":[…]}` names what it shows, and
`{"action":"scan"}` or `{"action":"tires"}` asks for a slow read. The iPhone looks for it at the first address of its Wi-Fi network, where a hotspot's owner normally
is. 

The iPhone sends lines too: `{"catalog":[…]}` once, `{"values":{"rpm":1648.25}}` for every new reading, and
`{"page":…,"sections":[…]}` and `{"status":…,"live":…,"warnings":[…]}`. Winter Mode only shows them. Nothing received
may ever lead to a climate button or any other message to the car, because anyone on the Wi-Fi can connect.

## Starting with the car

The head unit doesn't boot when the car starts, it wakes up. When it goes to sleep, `com.autochips.quickbootmanager`
force-stops every app that isn't on a system whitelist, and a force-stopped app gets no broadcasts. So the app has to be
*opened* by the head unit: setting it as the navigation app that starts with the unit is the way to do that.
The `QB_POWERON` and `BOOT_COMPLETED` receivers only help if the app wasn't force-stopped.
