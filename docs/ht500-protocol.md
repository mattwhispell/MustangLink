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
| `42` | interval ms:u16, `01`, PIDs | OK. 50 ms gives ~10 values/s, shared by all PIDs. Duplicates are dropped |
| `46` | `01` / `00` | starts / stops streaming |
| `61` | `2B 04` | handle of the transmission temperature, after 3-10 s. `00 00` = none. Not while streaming |
| `62` | handle | handle, then a double: 1/16 °C |

Streamed values: `DA 46 length 00 01 PID A [B] checksum`, with the standard SAE J1979 formulas.

**Don't add commands without proof that they only read.** `80` with sub-command `06` may erase trouble codes, `8C`-`8E`
belong to the oil-life reset, and `01`, `3F`, `E5` and `E7` aren't fully understood.
