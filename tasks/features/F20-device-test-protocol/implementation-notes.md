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

## Slice S2 — first device findings: the phone's Health calls, and today's dot on a rest day (2026-12-13)

Pete's first phone-only run (iPhone 17 Pro, iOS 27.2.1) found two gaps:
1. **The phone never asks for Health sharing, and never writes a workout logged on it alone.** F16 S3 built both
   calls (`requestAuthorization()`, `saveWorkout(metadata:start:end:)`, the latter refusing a workout a watch took
   part in through `watchTookPart`), but nothing in the phone app calls them. F16 device steps 1 and 12 cannot pass.
2. **Today's dot on a rest day.** The strip marks today with an orange date and an orange dot whatever the day
   holds, which on a rest day reads as "a session today". Pete: a rest day has no dot.

**Plan**
- [x] `WeekStrip.Mark.todayRest`: today with nothing planned and nothing trained. The date in orange, no dot;
      VoiceOver reads "Today, rest day". Today's `mark(of:)` gives it when today is neither trained nor planned.
- [x] `PhoneHealthSession` (LedgerAppKit): the phone's `WorkoutSessionClient` over the host, bound when the app has a
      health store, as `UITestFailingFinishSession` is.
      - `start`: asks for sharing first when it is not yet answered and this run has not asked (the watch's
        `authorizationAskingOnce` rule), then starts. A request that fails is logged; the start goes on.
      - `finish`: the host's answer as it is; then, in a task of its own, the workout is saved to Health with the
        watch's metadata (program name, day name, volume, done sets) and its record stored in `workout_health`.
        `watchSavesThisWorkout` and `notAuthorized` are no failures; any other error is logged.
- [x] Tests: the strip's marks; the session's ask-once, save, refusal and record paths over the fakes.
- [x] `HealthWorkoutMetadata(_:activeProgram:)` (LedgerDomain): one builder for the metadata, which the watch's
      session end now uses too.

**Rulings**
- The phone's session is built once with the health store and bound in place of the host; without a health store
  (tests, previews) the host is bound as before. A UI-test launch has the live health store but not these calls
  (`Environment.asksForHealth`): HealthKit's sheet would cover every smoke test's first start. `Environment` moved
  to `AppComposition+Environment.swift` to keep `AppComposition.swift` under the length limit.
- The save runs after `finish` answers, in a task the session keeps (`savesSettled()` for tests): the receipt never
  waits on HealthKit. A save lost to the app being killed in that moment is not retried; the workout stays in
  History. A durable outbox is not worth it for a phone-only workout with no heart rate.
- The phone asks for sharing at every start until the status is answered, once per run, as the watch does
  (`authorizationAskingOnce`): a lifter who dismissed the sheet with the app killed is asked again next launch.
- Today's dot: the property-test oracle, the row tables (lower-case `t`) and the accessibility trees follow the new
  mark; four Today snapshot references are re-recorded (rest day, resume on a rest day, no program, block done).

**Not here:** the phone's start never asks the watch to start either (`requestWatchStart()` has no caller), so F20
scenario 1 cannot pass yet. Raised with Pete as its own slice.
