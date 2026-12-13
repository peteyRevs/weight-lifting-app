# F20 — implementation notes

## Slice S1 — live sync on the Diagnostics page (2026-12-12)

The brief planned a new `DiagnosticsScreen` in FeatureSettings and a `DiagnosticsSnapshot` on
`WorkoutSessionClient`. Neither is needed: F07 already ships a Debug-only Diagnostics page on both devices
(`DebugMenu` › Diagnostics, `DiagnosticsPage`), fed by each composition's `diagnostics()`, and it already shows
Health's authorization and every table's row count (`workout_event` included). S1 adds what it lacked and makes it
reachable mid-workout on the watch.

**Plan**
- [x] `LocalWorkoutSessionActor.diagnostics()` (LedgerSync): the live workout, the contiguous seq vector a handshake
      would carry for it, how many workouts' logs the store still holds, handshakes sent and received, and when the
      last one was. Read without queuing, so a hung operation never hides the page.
- [x] `CompositeTransport.diagnostics()`: the connection the workout screen shows, whether mirroring is degraded
      now, and how many times it hung since launch (R1 §2.5 #2: "record `mirroringDegraded` on every run").
- [x] `LiveSyncDiagnostics` (LedgerSync) reads both and formats the lines, as `HealthAuthorization.diagnosticsLabel`
      does in LedgerHealth: not localised, Diagnostics is Debug-only.
- [x] Both compositions add a "Live sync" section between "App" and "Rows" (`debug.diagnostics.sync.*`).
- [x] The page reloads every second while open, so a tester can watch it while logging on the other device.
- [x] The watch's session list: a long press on its "{done} OF {n} DONE" header opens the Debug menu (Debug
      builds), as the idle title's does, so the page opens mid-workout.
- [x] The protocol's text says where each value is read.

**Rulings**
- The vector shown is the contiguous one (`1 … n` held), not the highest seq: it is what a handshake compares, so two
  devices that show the same vectors have nothing to replay. A hole shows as a lower number.
- "Event-log count 0" between scenarios reads as "Open logs 0" (workouts whose log is not compacted); the
  `workout_event` row count under Rows says the same in rows.
- The Release build carries the two small `diagnostics()` readers and the counters; the page and its menu stay
  `#if DEBUG` (criterion 4).
