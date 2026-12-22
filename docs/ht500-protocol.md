# Hyper Tough HT500 protocol

The HT500 (made by Innova, for the RepairSolutions2 app) says it is an ELM327 but never answers an OBD request. It
speaks its own protocol, decoded from a Bluetooth capture. No pairing, no login.

Bluetooth LE: name `CodeReader…`, service `FFF0`, notifications on `FFF1`, writes to `FFF2`. The same frames work over
Classic Bluetooth (name `OBDII`), which iPhones can't use.

## Frames

| Direction | Layout |
|---|---|
| To the adapter | `AD` command length:u8 payload checksum |
| Data | `DA` command+1 length:u16 LE payload checksum |
| Status | `DD` command+1 `02 00` code:u16 checksum. `C1 00` = OK |

The checksum is the low byte of the sum of everything before it. `DD C3 …` arrives by itself every ~18 s.

## Commands the app uses

| Command | Payload | Answer |
|---|---|---|
| `E1` | | firmware versions; tells us it's this kind of adapter |
| `47` | | OK |
| `48` | | OK after ~5 s, once the car's network was found |
| `41` | | list of the OBD mode 01 PIDs the car supports |
| `43` | | clears the PID list |
| `42` | interval ms:u16, `01`, PIDs | OK. 100 ms gave ~7 values/s and 50 ms ~10, shared by all PIDs; in the car 30 ms was the fastest at 10.4, so ~10 is the adapter's own limit. Duplicates are dropped |
| `46` | `01` / `00` | starts / stops streaming |
| `45` | | reads the PID list once, ~0.13 s for one PID. Used for PID 01, the check-engine light, and for asking (below) |
| `61` | item, `04` | a handle, after 3-10 s. `00 00` = none, status `C2 05` = not available now. Not while streaming |
| `62` | handle | handle, then a double |
| `80` | `04 00 00 00 65 00 00 00 04 00 03 00` | list of the car's modules |
| `80` | `04 00 00 00 65 00 00 00 04 00 05` module `00 FF FF` | that module's trouble codes, or `02 00 00 00 11 00 00` after ~5.5 s if it isn't fitted |

Timing in the capture: a stream needs ~1 s before its first value and pauses ~0.3 s after each round of the list. `43`
and `42` take ~45 ms each. So asking for the list again and again with `45` should beat a stream, and lets slow sensors
join only when they're due. Whether `45` answers for a list of several PIDs was never seen; the app compares both ways on
the first drive and keeps the faster one.

Items for `61`: `2B` transmission temperature (1/16 °C); tire pressures (1/20 psi) `2F` left front, `31` right front, `30`
and `32` the rears. Tire sensors only answer after the car has been driven.

Streamed values: `DA 46 length 00 01 PID A [B] checksum`, with the standard SAE J1979 formulas.

**Don't add commands without proof that they only read.** `80` with sub-command `06` may erase trouble codes, `8C`-`8E`
belong to the oil-life reset, and `01`, `3F`, `E5` and `E7` aren't fully understood.
