# fcore

FreedoomVPN's Go package. It is bound **together with** XTLS/libXray into one
library (`libXray.aar` on Android), because libXray allows one Go runtime per
process. Java gets `libXray.LibXray` (unchanged) and `fcore.Fcore`.

- Build: `build_scripts/app/fcore.py` reruns `gomobile bind` from this module
  for both packages after libXray's own build. libXray is checked out next to
  the App at `LIBXRAY_REF` (`replace => ../../libXray`), so Xray-core is the
  version libXray pins.
- API: `Fcore.invoke(json)` with `{"method", "payload"}` →
  `{"success", "data", "error"}`.
  - `version` → `{"api": 1}`.
  - `probeDownload` → GET `url` through `outboundTag` of `xrayJson`
    (outbounds only) in a private Xray instance. Reports first byte, bytes,
    kbit/s, `complete`; `stalled` (bytes arrived, then no progress for
    `stallMs`); `cutOff` (the stall came after `stallAfterMin..Max` bytes:
    DPI-style); `drop` (speed of the last `endWindow` bytes below
    `dropRatio` × speed of the first `startWindow` bytes) with
    `startKbps` / `endKbps`.
- Android calls it from the App process (`FreedoomCoreApi`), outside the
  tunnel. Windows follows with the desktop library.
- Checks: the `fcore` job of the Validate workflow (`gofmt`, `go vet`,
  `go test`).
