# SOAT — Nurse Call Relay

Hospital call-button system: a patient presses an ESP32 button in their room, the
Android service picks up the call and relays it to the nurse's **Wear OS watch**.

[![Android](https://img.shields.io/badge/Android-Kotlin-3DDC84?logo=android&logoColor=white)](app/)
[![Wear OS](https://img.shields.io/badge/Wear%20OS-supported-4285F4?logo=wearos&logoColor=white)](app/install-watch.sh)
[![ESP32](https://img.shields.io/badge/ESP32-firmware-E7352C?logo=espressif&logoColor=white)](esp32-firmware/)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

## How it works

```
ESP32 call button  ──WiFi──>  backend  ──poll──>  Android service  ──>  Wear OS watch
     (room N)                                     CallMonitorService      notification
```

1. Each room has an ESP32 button flashed from `esp32-firmware/`.
2. `CallMonitorService` runs as a foreground service and polls for open calls.
3. `PollPolicy` backs the interval off when idle so the phone is not drained.
4. Calls are matched to a human-readable room label and pushed to the paired watch
   via `WatchToken` / `TokenSyncService`.
5. `BootReceiver` restarts the service after a reboot, so the phone needs no
   manual start.

## Layout

| Path | What |
|---|---|
| `app/` | Android client (Kotlin), package `uz.soat.reminder` |
| `app/install-watch.sh` | Side-loads the companion build onto a paired watch |
| `esp32-firmware/` | Call-button firmware, copy `src/config.h.example` to `config.h` |
| `docs/` | Design notes and review specs |
| `RUNBOOK.md` | Deployment and on-call procedure |

## Build

```bash
./gradlew :app:assembleDebug          # phone APK
./gradlew :app:testDebugUnitTest      # PollPolicy / RoomLabel / WatchToken tests
./app/install-watch.sh                # push companion build to the watch
```

CI runs on every push: `.github/workflows/ci.yml` (unit tests) and
`desktop.yml` (desktop build).

## License

Apache-2.0 — see [LICENSE](LICENSE).
