# Deckard Surface Comparison

**Initial review:** 2026-11-17

**Latest review:** 2026-11-28

**Status:** Source review and initial local MK3 bench complete; display backlight
verified, D0 field read/write verified, sensitivity/velocity semantics still open.

## Scope and evidence

This review compares Deckard's MASCHINE integration with CompleteControl and
its CornucopiaSoundSystem client (formerly Paulinche; internal targets still
use that name). Deckard is a full groovebox, so musical application
features are distinguished from reusable surface infrastructure.

Initial review revisions:

- [Deckard `afcc9a8`](https://github.com/Panic-Signals/Deckard/tree/afcc9a82cbede43d64369cc35e0b6c25098f7a74),
  committed on 2026-11-16.
- CompleteControl `0d7a0cdb576644f564df43debba01c9594e2fb8d`.
- Paulinche `525ff7f8cbb83b303ead633b0239f5db0a787ceb`.

Findings come from source, documentation, tests, and existing screen images.
The initial and 2026-11-21 source reviews did not run Deckard or a new hardware
benchmark. Their external hardware findings are attributed to Deckard. The
2026-11-28 local bench below adds separate CompleteControl hardware evidence. Some Deckard documents still describe older
NI-script paths or unfinished features that current source implements, so the
current driver and controller scripts take precedence for implementation facts.

## Follow-up: 2026-11-21

### Revisions and changed scope

Compared the initial Deckard revision with
[Deckard `f2b5ea3`](https://github.com/Panic-Signals/Deckard/tree/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe),
committed on 2026-11-19: eight new commits, touching 56 files. CompleteControl
remains at `0d7a0cdb576644f564df43debba01c9594e2fb8d`; the client is now at
`df58201daab8a5cebfaf542b3a745e169ccf74c4` in `CornucopiaSoundSystem`.
This follow-up changes documentation only.

The MK3 protocol decoder, display codec, and `docs/mk3-usb.md` have no changes
in this delta. Priorities 1 and 2 below therefore remain the same external
findings awaiting local hardware validation. This follow-up reviewed source
and regression assertions; it did not run Deckard, its tests, or a new timing
benchmark.

| New commit | Change | Relevance here |
| --- | --- | --- |
| `88cbb25` | Earlier controller dispatch, cheaper document/engine adoption, on-beat transition handling | Strongest new learning; investigate our complete input-to-audio path and live-edit preparation. |
| `013105f` | Auto-length recording survives pattern/group changes and deletion | Useful test scenarios for recording ownership and stable target identity. |
| `4bdc695` | Release held synth/sampler/plugin notes on mute | Distinguish held-note release from one-shot tails and avoid unintended resume on unmute. |
| `08dc945` | Pinned held pages survive restarts | Useful hands-free workflow beyond our current momentary picker. |
| `4c45b87` | Render bus-Sound side-chain sources before listeners | Groovebox audio-graph correctness; no identified CompleteControl transport gap. |
| `898bb52` | Automation indicators and ERASE + encoder touch | Useful display/command interaction for our modulation workflows. |
| `f076dac` | Allocate modulation targets missing from saved NKS pages | Plugin-host-specific; no direct requirement for the tracker surface. |
| `f2b5ea3` | Clear automation for the shown channel in its playing pattern | Good example of explicitly resolving shown, edited, and playing contexts. |

The complete change set is available in the
[pinned comparison](https://github.com/Panic-Signals/Deckard/compare/afcc9a82cbede43d64369cc35e0b6c25098f7a74...f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe).

### Scheduling: reduce work before raising priorities

The [timing change](https://github.com/Panic-Signals/Deckard/commit/88cbb25a00542b32b351ecf41adb381abf6d1b23)
does several concrete things:

- [MK3 input](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/apps/viewer/src/mk3_io.rs#L487)
  uses a 1 ms read timeout instead of 2 ms and dispatches received pad events
  before LED and feature-report writes. A sequence number avoids cloning an
  unchanged LED state on every input-loop pass. The separate display worker
  was already present at the initial review.
- The [application pass](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/apps/viewer/src/main.rs#L11822)
  processes hardware/MIDI and follows edits before plugin timers, UI panels,
  and screen rendering. Pad notes already had a direct engine path; general
  controller commands still depend on an application pass.
- [Scene and pattern-span edits](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/crates/doc/src/arrange.rs#L334)
  patch the model instead of decoding the whole project tree. Plugin state
  chunks use shared immutable storage, and engine adoption skips duplicate
  timeline construction.

These are dispatch-order and workload changes, not evidence of different OS
thread priorities or measured 1 ms input-to-sound latency. The new source does
not establish a performance winner. CompleteControl already separates display
and small state-report output and uses asynchronous input; replacing that with
a polling loop would not follow from this finding.

Our client still delivers pads through
[MainActor tasks](../../CornucopiaSoundSystem/Sources/PaulincheCompleteControlAdapter/CompleteControlSurfaceAdapter.swift).
Its [playback engine](../../CornucopiaSoundSystem/Sources/PaulincheEngine/RealtimePlaybackEngine.swift)
stages a pending song and applies it at the beginning of a render cycle.
[Renderer updateSong](../../CornucopiaSoundSystem/Sources/PaulincheEngine/RealtimeSongRenderer.swift)
then rebuilds the song-modulation plan, resolves active instruments, and
rebuilds mix/pan arrays on the audio thread. If the control lock is contended,
the render cycle returns silence rather than blocking. These are concrete
profiling targets, not proof that a user-visible dropout has occurred.
Simple channel-mix changes already have a dedicated pending update, and
audition already uses a command queue; a future change should preserve those
useful separations.

**Recommended investigation:** Timestamp input receipt, adapter delivery,
command execution, engine acceptance, and first rendered sample. Exercise
fast pad rolls alongside live edits and display/UI load, including a covered
or minimized app. Measure distributions and dropped/reordered events, not
only averages. Profile render-cycle song updates and preparation work. If
needed, prepare immutable playback data off the audio thread and publish a
bounded swap, or introduce a performance-input path with explicit ordering,
note ownership, and recording semantics. Raising task priority alone does not
remove these dependencies. This investigation is documented, not implemented.

### A grace window changes musical behavior, not physical latency

Deckard's
[catch_beat_hits](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/crates/engine/src/lib.rs#L3752)
can catch a just-missed hit after an unmute or pattern switch, or fade a hit
that just fired before a mute/drop arrived. The window is the smaller of
55 ms and half a sixteenth note. It distinguishes pattern switches from note
edits and avoids selected duplicate triggers. MIDI/cue events and probabilistic
catch-up notes are excluded. This cannot change audio already delivered to
the output device, and it can produce a late attack.

The adjacent engine regressions assert catch-up without retriggering an
already-sounding part, waiting until the next cycle for a note inserted behind
the playhead, and preserving a one-shot tail when muting farther into the beat.
Those are useful deterministic scenarios. A tracker should first define its
immediate versus row/pattern-quantized transition semantics; do not silently
apply this groovebox policy to MOD playback, deterministic exports, or normal
pattern editing.

### Surface workflow lessons

- **Show automation where the encoder acts.** Deckard now marks modulated
  parameters on the MK3 and provides ERASE + touching/turning the matching
  encoder. Its
  [interaction regression](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/apps/viewer/src/surface_step_mod_tests.rs#L89)
  checks the indicator, one undo step, restoration by undo, and pattern-specific
  visibility. It also suppresses Touch Auto-write for an erased knob until
  release, avoiding immediate re-creation. For our modulation pages, the
  reusable lesson is a visible state and a common command for clearing the
  explicitly selected scope, not adding a view-only deletion callback.
- **Pin a held page without holding the button.** Deckard persists both the
  pinned-page set and the currently open pinned page, including reload/restart
  behavior covered by its
  [surface test](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/crates/surface/src/tests.rs#L3989).
  Our [hold-action overlay](../Sources/KontrolSurfaceKit2/HoldActionOverlay.swift)
  is momentary and already persists the selected client value; it does not
  provide this generic page-pinning policy. Pinning is a useful optional
  workflow, with client-owned persistence and explicit close behavior.
- **Separate focus from playback targets.** The latest automation-clear
  change uses the shown channel but resolves its currently playing pattern.
  This is worth specifying explicitly for any analogous tracker action.
  The recording fixes also add deletion/reindexing and mid-take pattern-change
  regressions. They are useful scenario ideas, not evidence that the same bugs
  exist in CornucopiaSoundSystem.
- **Define mute ownership.** Deckard now releases held notes across sampler,
  synth, plugin, and ahead-rendered paths, separately from one-shot tails.
  Its [regression](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/crates/engine/src/lib.rs#L7821)
  is useful inspiration for app-level mute/unmute and held-pad tests. Keep
  that behavior in the application/engine, not the USB decoder.

### Updated judgment and next decisions

We are not ahead everywhere. CompleteControl retains specific advantages in
known firmware-case reconciliation, a reusable production-protocol simulator,
and MK2/MK3 integration. Deckard remains ahead in exposed hardware settings,
editable mappings/themes, and musical pressure use, and now offers better
examples of automation feedback and persistent held pages. Its scheduling
changes identify real opportunities in our client, but do not establish a
measured latency ranking.

Keep hardware priorities 1 and 2 unchanged until access is provided. Add the
client's input/adoption timing investigation to the subsequent performance
decisions; evaluate automation feedback and optional page pinning as product
workflows. No new hardware tests or production changes were made in this
follow-up.

## Assessment

CompleteControl already has a comparable surface foundation and more explicit
coverage for several known MK3 firmware edge cases. Its reusable Swift DSL,
production-protocol simulator, and device isolation remain good foundations.
There is no evidence here that replacing that architecture would help.

Deckard is ahead in user-editable controller behavior, hardware settings, and
musical use of pad pressure. Its recent velocity measurements offer concrete
evidence worth reproducing. These are targeted opportunities for improvement,
not evidence of an overall performance winner.

| Area | Comparison |
| --- | --- |
| Display transport | Both send changed row bands and use literal, repeat-pair, and skip commands. CompleteControl also chooses an uncompressed fallback when compression does not save bytes. |
| Pad protocol robustness | CompleteControl explicitly reconciles conflicting records and handles verified stale-pressure and release quirks. Deckard's sequential decoder is simpler. Our advantage is supported for those known cases, not every possible firmware. |
| Hardware-free development | CompleteControl provides full MK3 and MK2 simulator profiles at the production daemon seam, plus a deterministic headless host. No comparable complete virtual controller was found in Deckard. |
| Customization | Deckard provides editable Lua pages and themes with automatic reload and retention of the last working version on load failure. Kit2 provides a typed developer API, but no equivalent end-user scripting layer. |
| Platforms and devices | Deckard targets macOS, Linux, and Windows, with MK3, Maschine+, JAM, and Launchpad paths at different maturity levels. CompleteControl covers the KONTROL MK2 family and MK3 on macOS through shared Kit2 APIs. |
| Pad expression | CompleteControl decodes and exposes pressure, but Paulinche currently discards it. Deckard uses pressure musically and records expression. |
| Pad-to-engine scheduling | Deckard delivers pad notes from its input thread directly to the engine. Paulinche delivers events through the MainActor. This identifies a measurement target, not a measured latency deficit. |

## Existing strengths to preserve

### Display pipeline and independent output scheduling

Deckard's [display driver](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/display.rs)
finds the first and last changed row, then encodes pixel-pair skips and repeats.
Its [display worker](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/apps/viewer/src/mk3_io.rs#L667)
runs separately from controls and LEDs and consumes the latest requested frame.

CompleteControl already combines a
[row-band reconciler](../Sources/KontrolSurfaceKit2/PixelDisplayReconciler2.swift),
[adaptive packet encoder](../Sources/KompleteKontrol/MK2DisplayPacketCodec.swift),
and separate display/state-report queues. The packet shadow is committed only
after a successful physical write in
[KontrolDeviceSession](../Sources/KompleteKontrol/KontrolDeviceSession.swift).
Keep that behavior, reconnect invalidation, and the legacy encoding override.
Neither implementation's source alone establishes better end-to-end latency.

Our existing [reactor notes](daemon-usb-reactor.md) document a hardware pass
with 104 pad LED edges: input callback to state-report write start had a
0 ms median and 2 ms maximum at 1 ms log resolution while OLED writes were
active. This is a narrow historical measurement, not input-to-sound latency or
a comparison with Deckard. Deckard also has an opt-in
[real-controller delivery harness](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/apps/viewer/src/controller_quality_tests.rs).

### Pad firmware handling and simulator coverage

Our [pad tracker](../Sources/KompleteKontrol/MaschineMK3.swift) and
[protocol regressions](../Tests/KompleteKontrolTests/MaschineMK3ProtocolTests.swift)
cover conflicting records within a report, pressure-only contacts, the neutral
sentinel, the firmware 1.4.6 Pad 14 touch-release shadow, and the repeating
positive-pressure shadow observed on Pad 12 after release. Preserve those
cases when changing velocity behavior.

Deckard's [pad decoder](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/lib.rs#L248)
tracks held state, accepts press markers, and ignores pressure from unheld
pads. It does not show equivalent reconciliation for our captured cases.

The [headless simulator plan and implementation status](Headless-Simulator-Host-Plan.md)
and [automation guide](automation-testing.md) describe our reusable test seam.
Simulator evidence does not establish physical pad feel, USB latency, or LED
appearance. The existing product-bound daemon endpoints also support the
bench-verified both-real KONTROL+MASCHINE configuration; mixed real/simulator
topologies still have deferred work in the [backlog](Backlog.md).

## Priority 1: Hardware brightness and pad sensitivity

Deckard implements three settings for which no corresponding CompleteControl
hardware setting was found:

| Setting | Deckard's reported protocol | Evidence |
| --- | --- | --- |
| Global LED brightness | Output report `0xF3`, one level byte `0...127`; its percentage setting maps to `percent * 127 / 100`. | [Driver](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/lib.rs#L366) |
| Display backlight | Feature reports `0xF8` and `0xF9`; read the report, replace buffer byte 8 with `0...100`, write the preserved report back. | [Driver](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/lib.rs#L391) |
| Pad sensitivity | Feature report `0xD0`; read the report, replace buffer byte 7 with `0...100`, write the preserved report back. Deckard limits this operation to MK3. | [Driver](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/lib.rs#L374) |

Buffer indices above refer to Deckard's HID buffers with the report ID at
index 0. They must be checked when adapting to our libusb report API, which
may pass the report ID separately.

Deckard attributes smooth global LED dimming to `0xF3`, separately from
per-lamp palette/level bytes. Its backlight notes report that writing either
panel's setting affects both panels. These claims require verification on our
unit; existing local per-lamp calibration should not be replaced blindly.
See its [USB findings](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/docs/mk3-usb.md).

**Bench workflow:** Use bounded,
explicit test routines for descriptor/report capture, preserved feature-report
read/modify/write, stepped brightness comparisons, sensitivity readback, and
reconnect/power-cycle behavior. Record firmware identity, raw reports, effects,
and restoration behavior. Keep ownership limited to MK3 HID/display interfaces;
audio, MIDI, and DFU remain untouched. Promote verified findings to the
canonical [Protocol Guide](Komplete-Kontrol-Protocol-Guide.md) with any eventual
implementation, then expose reusable behavior through Widget Lab and focused
coverage.

### Local bench results: 2026-11-28

Connected hardware: S61 MK2 `17cc:1620`, firmware 0.6.0, and MASCHINE MK3
`17cc:1600`, firmware 1.4.6. The initial bench used bounded diagnostics
through the existing connection.
The resulting [typed daemon/Kit2 settings API](Komplete-Kontrol-Protocol-Guide.md#client-surface-settings-api)
now exposes the verified backlight and sensitivity fields, with preserved-report
writes and full readback verification. Output reports remain limited to
`0x80`/`0x81`; no velocity defaults changed.

On the MK3, `F8` and `F9` each returned 11 bytes including the report ID.
Buffer byte 8 was initially 100. Setting either report to 20 changed the
readback of **both** reports to 20; the owner independently confirmed both
physical panels dimmed together. Both original reports were restored and
compared byte for byte. `D0` returned 33 bytes; buffer byte 7 was initially 75.
Values 25, 50, 75, and 100 were written and read back, with all other bytes
preserved and exact original-report restoration verified.

A final input capture used one unchanged, running MASCHINE daemon for four
10-second phases. The observer sent no registration or commands and received
raw input over the existing text socket. A separate EP0-only feature worker
changed D0; it claimed/detached no interfaces and did not restart the daemon.
The owner confirmed normal input still worked afterward.

| D0 byte 7 | Pad reports | Native strike records | Touch records | Native strike median |
| --- | ---: | ---: | ---: | ---: |
| 75, before | 46 | 9 | 0 | 174 |
| 25 | 75 | 3 | 7 | 196 |
| 100 | 81 | 0 | 12 | none |
| 75, after | 98 | 3 | 14 | 173 |

These are raw records, not reconstructed musical notes. The same setting 75
produced very different native-strike/touch proportions before and after.
Human force was uncontrolled, the native-strike subset is threshold-selected,
and no reference Maschine MIDI was recorded. This establishes working input
while changing the candidate field, not a calibrated sensitivity direction,
curve, recommended default, or parity with Maschine. The initial longer pilot
also showed strong drift between its reference phases.

Retained evidence: [feature transfers](../Tests/Fixtures/MK3SurfaceSettings/feature-test.txt),
[compressed raw pad capture](../Tests/Fixtures/MK3SurfaceSettings/pad-sequence.log.gz),
and [structured phase summary](../Tests/Fixtures/MK3SurfaceSettings/pad-summary.json).
The [canonical protocol guide](Komplete-Kontrol-Protocol-Guide.md) records the
verified layouts and remaining limits.

Reproduce through the existing daemon:

```sh
swift build --product MK2USBSpy
sudo Scripts/mk3-settings-capture.sh | tee /tmp/cc-mk3-settings.txt
sudo Scripts/mk3-settings-capture.sh --test | tee /tmp/cc-mk3-settings-test.txt
sudo python3 Scripts/mk3-pad-bench.py --seconds 10 | tee /tmp/cc-mk3-pads-live.txt
Scripts/mk3-pad-summary.py /tmp/cc-mk3-pads-live.txt --json
```

An earlier direct-HID capture stopped/restarted the daemon and detached HID
interface 4. Input then failed after handoff despite valid feature readback
and existing LCD content; restarting the daemon did not recover it, while
power cycling did. A single direct USB session kept input alive internally,
but its final handoff reproduced the failure. Clearing the HID endpoint's
halt/data-toggle state did not fix that handoff. The libusb macOS backend
implements detach/attach through whole-device re-enumeration even when called
with one interface number. That is a concrete lifecycle concern, not proof of
the exact fault. The new diagnostic paths therefore avoid daemon handoff and
interface detach entirely. Production lifecycle behavior is unchanged.

S61 descriptor capture also declares `F3` output and `F8`/`F9` features. No
S61 settings were written in that initial pass; the subsequent S61 acceptance
below separately verifies its brightness field.
`F3` global LED dimming remains untested; it is output-only according to Deckard,
so agree on a final level before testing rather than promising exact rollback.

## Priority 2: Velocity curves against Maschine

Deckard documents approximately 500 notes in eleven runs against Maschine 3
on one MK3, pad 1, measured on 2026-11-14. It concludes that sensitivity is
applied by the controller and velocity normally comes from the first press
report, rather than a later pressure peak. About 3 percent of notes did not
match the first report observed by its logger. The recordings are not included
in its repository, and these findings have not been reproduced here.

Its fitted model uses `u = sqrt(p / 4095)` and
`v = max(1, round(127 * min(1, m*u + (1-m)*u^n)))`:

| Scaling | m | n |
| --- | --- | --- |
| Soft 3 | 1.71 | 2.5 |
| Soft 2 | 1.50 | 2.5 |
| Soft 1 | 1.26 | 2.5 |
| Linear | 1 | Irrelevant when m is 1 |
| Hard 1 | 0.82 | 4 |
| Hard 2 | 0.60 | 4 |
| Hard 3 | 0.32 | 4 |

Sources: [measurement description](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/docs/mk3-usb.md)
and [implemented curves](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/apps/viewer/src/mk3_io.rs#L42).

Our [velocity calibration](../Sources/KontrolSurfaceKit2/PadVelocityCalibration.swift)
currently maps linearly between a default strike floor of 8 and ceiling of
768, with separate pressure calibration. It deliberately recovers light
contacts and saturates earlier than the full raw range. This may feel good,
but is not evidence of matching Maschine. The choice of the first strike
sample is already aligned in principle; the new learning concerns measured
curves and the interaction with hardware sensitivity.

**Deferred bench work:** After hardware access is provided, build routines
that correlate timestamped raw HID press reports with Maschine MIDI output
over a shared monotonic clock. Capture firmware, hardware sensitivity,
velocity scaling, and pad identity. Compare the first report and alternative
short peak windows, report pairing failures, and retain raw captures so fits
can be audited. Use repeated light, medium, and hard hits across multiple
pads; separate fitting and validation data. Evaluate both Maschine parity and
the current light-playing profile before selecting defaults. Preserve soft-hit,
release, stale-pressure, and MIDI velocity-zero regressions.

## Priority 3: Use pad pressure in Paulinche

CompleteControl already exposes pad pressure and can synthesize polyphonic
MIDI pressure. Paulinche's
[adapter](../../CornucopiaSoundSystem/Sources/PaulincheCompleteControlAdapter/CompleteControlSurfaceAdapter.swift)
currently drops pressure events, including those produced by its pad
synthesizer. The missing piece is application behavior rather than basic
device decoding.

Deckard's [Touching implementation](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/apps/viewer/src/mk3_io.rs#L107)
uses held pressure for Note Repeat velocity, polyphonic expression, channel
aftertouch, or a chosen CC, with curves and ranges. Its application can record
expression. For Paulinche, choose useful musical targets and recording
semantics before implementing a general modulation system. Maintain the
command-first adapter boundary and deterministic song/engine behavior.

## Priority 4: Measure pad latency under UI load

Deckard's [MK3 input thread](https://github.com/Panic-Signals/Deckard/blob/f2b5ea3709b3f1e7f5d0407234a24fd9f096a2fe/apps/viewer/src/mk3_io.rs#L439)
delivers pad notes directly to the engine, independently of the UI event pass.
It now uses a 1 ms HID read timeout (2 ms at the initial review), dispatches
input before LED/feature writes, and retains a separate display worker. Our daemon uses
asynchronous libusb input and a kqueue reactor; those transport designs alone
do not establish an audible winner.

In Paulinche, the adapter schedules input delivery on the MainActor before
the app reaches its audition engine. Measure input-to-engine and, separately,
input-to-audio timing during scrolling, expensive UI updates, fast pad rolls,
and concurrent display transfers. Include tail latency and lost/reordered
events. Include the live-song adoption work identified in the 2026-11-21
follow-up above. Only introduce a separate performance path if measurements justify
it, while preserving routing, note ownership, recording, and command semantics.

## Additional opportunities

- **Encoder jitter suppression:** Deckard's
  [direction-aware filter](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/crates/mk3/src/lib.rs#L172)
  accumulates a one-count reversal until it becomes a real movement. Our raw
  MK3 decoder emits each nonzero wrapped delta. A focused capture can determine
  whether this improves stable values without impairing deliberate fine edits.
- **Themes and mappings:** Deckard's
  [controller API](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/docs/controller-api.md)
  and [theme system](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/THEMING.md)
  provide useful inspiration for editable semantic palettes and mappings.
  This does not justify replacing Kit2's DSL with Lua. If live reload is
  introduced, prefer filesystem notifications over Deckard's periodic scan.
- **Device breadth:** Deckard's
  [MK3/Plus notes](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/docs/mk3-usb.md)
  describe shifted interfaces for Maschine+ in controller mode, explicitly
  untested on the author's hardware. Its
  [JAM notes](https://github.com/Panic-Signals/Deckard/blob/afcc9a82cbede43d64369cc35e0b6c25098f7a74/docs/maschine-jam.md)
  report Windows use with incomplete validation elsewhere. Treat these as
  leads for future profiles, not permission to broaden our supported IDs
  without captures and hardware coverage.

## Agreed continuation

Hardware access was provided on 2026-11-28. The initial bench above verifies
MK3 backlight behavior and preserved D0 field read/write. The subsequent S61
pass also verifies common display brightness on firmware 0.6.0. Global LED dimming,
controlled sensitivity tests, and velocity correlation against Maschine remain
open. Widget Lab provides common display brightness on these two verified
profiles and four-stage hardware sensitivity on MK3 firmware 1.4.6 through the
typed ccd API. Host velocity/pressure calibration defaults remain unchanged.

Keep the current CompleteControl architecture. Use the resulting measurements
to decide which settings and velocity profiles to implement; pressure use,
latency work, jitter filtering, and end-user customization are subsequent
product decisions.


### Widget Lab / ccd API acceptance: 2026-11-28

The installed ccd now exposes the typed settings API described in the Protocol
Guide. Its real MK3 path read brightness 100, set/read back 60, then restored/read
back 100 while preserving the independently selected sensitivity 0. The owner
confirmed that physical pad input and E1 **HW SENS** both continued working after
the daemon update. Widget Lab was rebuilt/restarted, both new screen layouts were
captured from the running hardware daemon, and the pad page was left open without
resetting the owner's sensitivity choice. The S61 was off and was not tested.

Validation: 421 Swift tests passed, including eight surface-settings tests;
the native headless MK3 → ccd → Kit2 → Widget Lab flow exercised both encoder
controls and confirmed their hardware-model readbacks. The catalogue covers
21/21 demos and HIG snapshots include the unsupported state. The older
`widget-lab-test.py` browser preflight uses MK2 automation frames and cannot drive
the MK3 browser; this acceptance uses native headless MK3 gestures instead.


### S61 brightness and 1.0 API follow-up: 2026-11-28

On S61 MK2 firmware 0.6.0, HID interface 2 returned 11-byte F8/F9 reports with
brightness at buffer byte 8. F8=20 changed both readbacks. The owner confirmed
both physical displays dimmed together and returned to their original level;
both full original reports were restored and verified byte for byte. Production
uses F8 and verifies both peers on S61 and MK3; S61 D0 is never queried. S49/S88
and other firmware are not included in that support claim.

The public pad-sensitivity setter now permits only 25, 50, 75, 100, retaining
75 as its default. Existing raw values remain visible until explicitly changed;
no startup default is written. This is an application policy, not a calibrated
measurement of NI's stages or the hardware's response curve. Brightness retains
fine control. Double-touch E1 resets pad sensitivity to 75; F2 reloads settings.

Rapid encoder turns exposed a control-channel startup race: legacy input text
could arrive before a new settings connection's first binary ACK. Kit2 now
retains a dedicated settings connection; binary control clients consume only
known bounded legacy prelude lines, and ccd serializes legacy writes with binary
classification. Failed SETs discard queued targets and trigger one fresh read.
The application version becomes 1.0.<Git revision count>; human protocol 4 and
binary framing version 1 are unchanged.

Final validation of the 1.0 changes: 426 Swift tests in 72 suites and all 34
Python script tests passed. Two native headless MK3 encoder stress runs sent
1,500 events each through ccd and Widget Lab (brightness and pad sensitivity),
with no settings errors/timeouts and matching final readbacks. Double-touch
restored sensitivity to 75 even when the opening value was 25. The catalogue
covers 21/21 demos; the three new HIG views were regenerated and visually checked.
S61 bench evidence is retained in
[the sanitized fixture](../Tests/Fixtures/S61SurfaceSettings/feature-test.txt).
