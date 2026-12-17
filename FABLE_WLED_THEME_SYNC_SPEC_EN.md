# Jukebox: synchronize WLED colors, animation modes and musical tempo

## Objective and scope

Implement an optional server-side integration so the physical RGBW strip follows the application's active visual palette and animation mode, with animation speed adapting to the musical tempo already detected by the application. Inspect the repository before implementing: this specification does not assume the names or structure of existing theme/audio modules. Reuse existing button handlers, theme state, audio-analysis events, power-state validation and WLED transport wherever appropriate.

Deliver working code, tests, environment examples and deployment instructions. Do not deploy to the Raspberry Pi or change hardware configuration automatically. Do not replace existing preset collections. **Tempo-following animation speed is now in scope. Exact beat/phase synchronization, per-beat flashes and real-time pixel streaming remain out of scope.** This supersedes the earlier specification's exclusion of all audio-driven physical lighting.

The intended experience is: the screen and strip share a color family; the existing animation-mode button changes their style; a faster song makes moving LED effects faster, and a slower song makes them calmer. WLED renders the effects locally. No new microphone, audio receiver, FFT pipeline or audio-reactive firmware is required.

## Actual installation

- Raspberry Pi 2 B, 1 GB RAM, 16 GB microSD; Phoenix/LiveView and an X11 Chromium kiosk.
- Source directory: `/home/jukebox/src/jukebox-app`.
- Release: `/opt/jukebox`; production environment: `/etc/jukebox/jukebox.env`.
- No database. Do not add a database just for lighting state.
- SMLIGHT A1-SLWF-03, WLED, WS2814 RGBW strip. User reports colors now work.
- Important wiring correction: WLED controller is powered continuously at **5 V**. Only the strip's **24 V** supply is switched by its dedicated DFRobot MOSFET, controlled by the existing power controller. WLED can remain reachable while the strip is electrically off.
- Preserve the working WLED LED type, color order, white-swap setting, GPIO16, pixel count and current limits. Do not call `/json/cfg` or upload firmware.
- The existing power daemon owns GPIO. Phoenix must not write GPIO directly or create another power daemon. No second MOSFET is needed.
- Existing documented env names include `JUKEBOX_STRIP_CONTROL` (`power` or `wled`) and `JUKEBOX_WLED_URL`. Confirm their implementation in the repository. Do not silently change the selected strip-control mode.
- Native audio analysis already feeds the application: loudness, beat/tempo estimates and confidence, with simulated inputs available in development. Confirm the actual server-side event schema and existing validity/freshness rules before implementing. Do not reopen or duplicate the PCM tap and do not interfere with Shairport or audio playback. If BPM or confidence is not exposed yet, adapt the existing event interface rather than inventing a second detector.

## Ownership and behavior

Treat animation mode, color palette, physical strip power, user light-on intent, brightness and accepted musical tempo as distinct state. Reuse their existing owners; do not introduce independent booleans that drift out of sync. One coordinator must compose the desired WLED state so palette, mode and tempo updates do not overwrite one another.

The palette should come from the same authoritative values as the UI. If the UI has named selectable themes, reuse their resolved colors. If cover artwork determines the UI palette, reuse that extraction result rather than extracting the artwork again. If extraction is currently browser-only, let the designated kiosk report a validated palette through its existing LiveView connection and normalize it server-side. Do not let any arbitrary remote viewing session continuously override the physical lighting.

Choose a deterministic maximum of three accent colors for the initial implementation. Prefer semantic primary, secondary and accent colors; avoid using dark background/text tokens as the main light colors. When there are four accents, choose/document a stable three-color subset per mode. Preserve all colors in the canonical theme model for a possible future custom-palette implementation.

Do not overwrite this app's actual palette with the example pastel values. Suggested fallback only: pink `#FF9FC7`, sky `#9DCDFF`, mint `#A4E8C1`; yellow alternative `#FFE29A`.

## Animation mapping

Use the existing application modes. These manual reference presets are supplied separately, IDs 201–206, but installations may allocate different free IDs. Runtime integration must not require these IDs to exist: send explicit state composed from the selected mode and the active UI colors.

| App mode | Effect | fx | pal | Baseline/fallback sx | Initial ix |
| --- | --- | ---: | ---: | ---: | ---: |
| calm | Solid | 0 | 0 | 40 | 128 |
| waves | Colorwaves | 67 | 4 | 45 | 128 |
| chase | Chase 3 | 54 | 0 | 70 | 110 |
| party | Bpm | 68 | 4 | 85 | 128 |

Palette 4 is built from the segment colors. Do not use Rainbow or another fixed palette that ignores the app colors. Bpm is an autonomous WLED effect, **not** audio synchronization. Do not claim `sx` is the track's BPM or that changing speed phase-locks the effect to the beat.

Inspect `/json/info`, `/json/eff`, `/json/pal`, and `/json/state` through the configured device URL. Validate supported effects against the actual installed firmware; reserved/missing entries must fall back to Solid using the primary color, with a diagnostic. Do not upgrade firmware automatically. Reuse existing segment bounds; default to segment ID 0, configurable, and reject a missing segment rather than changing the whole layout.

## Tempo-following behavior

### Inputs and scope

Subscribe once on the server to the existing audio-analysis stream. Reuse its real BPM estimate, confidence, playback status and session/track changes. A browser animation timer or the UI's fixed-tempo fallback is **not** evidence of a detected musical tempo. Simulated tempo is allowed only through the existing development/test source and must be visibly identified as simulated.

Keep this feature independent of loudness: a louder passage must not automatically become a faster effect. Do not modulate master/segment brightness, effect intensity, RGBW channels or power from audio in this change. Existing screen-side audio animations remain unchanged.

The native analyzer can report half/double tempo or an incorrect tempo. Filtering can reduce jumps but cannot guarantee musical correctness. Do not present this integration as beat-accurate or add prediction/audio-delay compensation for this feature.

### Validation, smoothing and fallback

Use a pure, testable tempo-to-speed state machine with monotonic time. The following are proposed implementation defaults, not claims about existing repository configuration:

1. Accept only finite BPM estimates in the inclusive range 40–240, from fresh analysis data while playback is active and confidence meets the existing application's configured threshold. Reuse that threshold and its actual scale; do not assume confidence is a calibrated probability. If the repository has no usable threshold, expose a documented adapter setting after inspecting the producer's semantics.
2. Use the existing stale-data rule (currently described as 500 ms without analysis frames) rather than allowing old data to become fresh on every worker tick. Track both the last received frame and the last **accepted** tempo. Continuous low-confidence frames must not keep an old tempo valid forever.
3. Smooth accepted BPM with a time-based exponential moving average: `alpha = 1 - exp(-dt / 2.0)`, with `dt` in seconds between accepted observations. Initialize from the first accepted BPM; do not initialize from zero. Avoid dependence on the analyzer's frame rate. After a stale period, reacquire from fresh data instead of smoothing across a long discontinuity.
4. For a candidate more than 25% away from the last accepted tempo, require approximately one second of consistent, valid observations before accepting the jump. A candidate band of ±10% is sufficient initially. Reset the candidate window on inconsistent/invalid data. This reduces rapid half/double-tempo oscillation without permanently rejecting a genuine tempo change. Do not apply this gate to the first estimate after a session reset.
5. On unreliable/missing tempo, hold the last accepted speed for at most 2 seconds since the last accepted estimate. Then move toward the current mode's baseline over 3 seconds. Fresh low-confidence frames do not restart this hold. If there has never been a reliable estimate, use the baseline immediately.
6. On pause/stop, a new track or a new analysis session, invalidate the old tempo and pending jump candidate. Start returning to baseline without the 2-second hold; a newly accepted estimate may interrupt that return. Use an existing track/session identifier or confirmed metadata change, not every progress/artwork update. Where track boundaries cannot be identified, document that limitation and retain the freshness safeguards.
7. Interpolate the desired `sx` in application state; send only integer values. Suppress changes smaller than 3 relative to the last successfully acknowledged `sx`. Ensure the final fallback/baseline value is sent once even if the remaining difference is smaller than 3. Retry failed sends according to the shared transport policy; do not mark failed values as applied.
8. Tempo-related writes, including fallback ramps, must be at least 500 ms apart: **at most two speed updates per second**, often none once stable. Coalesce to the latest target; never enqueue one message per audio frame or per beat. Reuse the shared single-in-flight worker and overall request limits below.

When a request is delayed or fails, recompute the desired speed from current state instead of replaying obsolete intermediate speeds. Use cancellable timers and injected clocks in tests, not blocking sleeps.

### Effect-specific mapping

WLED's `sx` is an effect-specific 0–255 parameter, not a universal BPM input. Use a small mapping function per supported effect. The following anchors are an initial **qualitative tuning proposal**, not measured beat-to-effect calibration:

| App mode / effect | sx at 60 BPM | sx at 120 BPM | sx at 180 BPM | No reliable tempo |
| --- | ---: | ---: | ---: | --- |
| calm / Solid | — | — | — | Static; no speed updates |
| waves / Colorwaves | 25 | 45 | 75 | Baseline 45 |
| chase / Chase 3 | 35 | 70 | 120 | Baseline 70 |
| party / Bpm | 45 | 85 | 140 | Baseline 85 |

Linearly interpolate between anchors and clamp below 60 / above 180 BPM to the endpoint speeds. The wider 40–240 validity range is for accepting credible analyzer estimates; it does not expand the effect speed range. Keep mappings in one documented, easily adjustable module/configuration, not duplicated in event handlers. No need to add an environment variable for every anchor.

Verify that each installed effect's speed parameter actually controls the expected motion rate. Inspect effect metadata (`/json/fxdata`) if available; do not require it on older firmware. If the proposed mapping behaves poorly, adjust the effect-specific mapping and document/test it. If an effect cannot support useful tempo following, retain its baseline with a diagnostic rather than changing the selected effect silently. The earlier Solid fallback for an unavailable effect also disables tempo writes.

A mode change uses the latest valid filtered tempo with the new effect's mapping, or its baseline if tempo is unavailable. It must not reuse another effect's numeric speed. Palette changes must not reset speed. Avoid adding strobe effects or claiming that 120 BPM produces exactly two visual cycles per second.

## API contract

Use server-side HTTP JSON POST to `/json/state`. No browser-to-WLED requests, no CORS workarounds, no exposure of WLED to the Internet. Device URL must come from trusted configuration, not an arbitrary URL submitted through LiveView.

Color arrays are logical `[R,G,B,W]`, integer components 0–255. Start with W=0, matching the user's current manual white-channel configuration. WLED handles the physical channel order. Do not swap RGB in Phoenix or change auto-white settings behind the user's back. White-channel extraction/calibration can be a later opt-in feature.

Palette-only example (values illustrative):

```json
{"tt":15,"udpn":{"nn":true},"seg":[{"id":0,"col":[[255,159,199,0],[157,205,255,0],[164,232,193,0]]}]}
```

Mode + palette example:

```json
{"tt":15,"udpn":{"nn":true},"seg":[{"id":0,"fx":67,"sx":45,"ix":128,"pal":4,"col":[[255,159,199,0],[157,205,255,0],[164,232,193,0]]}]}
```

The mode example uses a baseline speed; when tempo following is active, compose it with the current mapped speed instead. Speed-only example:

```json
{"udpn":{"nn":true},"seg":[{"id":0,"sx":58}]}
```

Speed-only requests must not contain `fx`, `pal`, `col`, `ix`, `on`, `bri`, `ps` or segment-layout fields. They must not restart/reselect an effect or reload a preset. `tt` must not be relied on to interpolate speed: perform speed smoothing in the application. When mode, palette and tempo change together, a single composed request is preferable to competing requests.

Ordinary theme/mode/tempo changes must omit `on`, `bri` and `ps`: they must not wake the strip, reset user brightness, or reload a fixed preset's colors. Apply only while the authoritative state allows lights. Explicit user-on / validated wake restoration is a different operation and may deliberately include `on:true` with the full desired mode/colors/speed. Use explicit on/off values, not blind retries of toggles.

Do not save presets on every color change (`psave` writes flash). Do not send pixel frames or HTTP commands at the analyzer's sample rate. Let WLED render continuously.

## Responsiveness and resource limits

Use a supervised worker/GenServer, not synchronous HTTP inside button events or LiveView callbacks. Maintain at most one HTTP request in flight across palette, mode, tempo and existing WLED commands; extend/reuse an existing transport rather than adding an independent writer. Coalesce pending updates with latest-state-wins semantics and deduplicate unchanged effective state.

Proposed default theme/mode debounce: 250 ms; ordinary state writes at most four requests per second overall. Within that budget, speed-only writes are limited to two per second; a combined ordinary state update that changes speed also counts toward the speed budget. Send event-driven updates, not a permanent 2 Hz heartbeat. A mode change or validated wake may include its correct initial speed immediately, while canceling pending older speed work; start the subsequent speed interval from that send. Explicit off/safety work has priority over ordinary animation updates and is not delayed by their debounce. It must not wait for a retry queue; hardware cutoff remains independent of HTTP.

Suggested defaults: total request timeout 1500 ms; bounded exponential retry 1, 2, 4, 8, then 15 seconds while appropriate. Preserve audio, button processing, kiosk performance and power transitions when WLED is unavailable. Rate-limit logs. Cancel queued activation work when standby, shutdown, user-off, disabled integration or an invalid power state occurs. Discard stale callbacks using a generation token or equivalent state-machine design.

## Power and off-state preservation

The existing daemon's mode and output state remain authoritative. Inspect the implementation, including the distinction between requested and applied outputs and WLED logical on/off.

1. Never command `strip on`, WLED `on:true`, or a preset simply because a new track/theme/tempo arrived.
2. While booting, standby, shutting down, unknown/stale power state, or user-off: keep the latest desired palette/mode in memory but send no ordinary palette/mode/speed updates. An explicit off/safety command is allowed. Cancel speed timers/pending writes; tempo freshness still expires normally. A controller reachable over Wi-Fi is not evidence that the strip is powered or authorized to turn on.
3. The 5 V WLED controller stays online during 24 V cuts. Do not wait for a Wi-Fi disconnect/reconnect to detect wake. Observe the actual power-daemon transition.
4. On legitimate wake/on, restore the latest palette/mode and existing remembered user brightness/on intent only after the hardware output has been authorized and applied. Include speed derived from a currently valid tempo, otherwise the baseline; never restore a persisted stale BPM. Follow the repository's existing preference rules; do not resurrect an old explicit on request after a newer off.
5. For standby/off, use an explicit WLED `on:false` when available to clear its logical state, coordinated with the power-daemon transition. A failed or slow network command must never delay or prevent the daemon's physical cutoff or shutdown. Detect and explain any coordination gap in the current repository rather than adding an independent GPIO controller.
6. Reconcile after network recovery or a WLED reboot: restore the latest permitted state, not the last completed request. Never force `on:true` when power state is unknown or user intent is off.
7. Respect the configured `power` vs `wled` button policy. Do not disable the MOSFET, reconfigure watchdog rules or silently switch control modes as part of this feature.
8. A future requirement for guaranteed absence of electrical transients or data-line back-power must be reviewed as a hardware concern; software sequencing alone does not provide that guarantee.

## Optional configuration (proposed, not claimed to exist)

Reuse existing WLED URL and strip-control settings. Add documented settings only when the repository has no equivalent:

```ini
JUKEBOX_WLED_AMBIENCE_ENABLED=false
JUKEBOX_WLED_FOLLOW_THEME=true
JUKEBOX_WLED_FOLLOW_TEMPO=true
JUKEBOX_WLED_SEGMENT_ID=0
JUKEBOX_WLED_TRANSITION_MS=1500
JUKEBOX_WLED_DEBOUNCE_MS=250
JUKEBOX_WLED_TIMEOUT_MS=1500
JUKEBOX_WLED_TEMPO_UPDATE_INTERVAL_MS=500
JUKEBOX_WLED_TEMPO_SMOOTHING_MS=2000
JUKEBOX_WLED_TEMPO_HOLD_MS=2000
JUKEBOX_WLED_TEMPO_FALLBACK_MS=3000
JUKEBOX_WLED_TEMPO_MIN_SX_DELTA=3
```

Default disabled in production until hardware acceptance. Validate ranges at startup. Convert milliseconds to WLED's transition units deliberately. Defaults for presets are modest (13–25% master brightness), but do not silently clamp or reset an existing user brightness choice; reuse the application's established brightness policy. Document any optional cap as a separate user-visible setting, not as electrical protection.

The master `AMBIENCE_ENABLED` flag gates both follow modes. Following tempo must be independently switchable without disabling the UI palette/mode integration. If `FOLLOW_TEMPO=false`, send no audio-driven requests and use each app-controlled mode's baseline; disabling it at runtime returns an eligible strip to baseline. Disabled/off-state cancellation takes precedence over that return.

`FOLLOW_THEME=true` enables the app's palette/mode ownership. If it is false, do not silently select an app effect just to enable tempo: apply speed only when the current WLED effect is known to be one of the supported mappings, respecting its current colors. Otherwise suspend tempo following with a diagnostic. Fully manual operation requires both follow flags off (or the master integration disabled). Prefer an existing state subscription/transport to detect manual effect changes; do not add high-frequency HTTP polling.

Validate the update interval as at least 500 ms, smoothing/fallback durations as positive, hold duration as non-negative and the speed deadband within 1–255. Document bounded accepted ranges and reject malformed values explicitly. Reuse the existing audio confidence/freshness configuration rather than inventing conflicting thresholds. These new env names are proposals: adapt to equivalent existing repository settings and explain any differences in the implementation handoff.

## Home Wi-Fi setup and LAN prerequisite

Include the following operator procedure in the repository documentation. It is a manual prerequisite, not code that Fable should execute remotely. The controller currently exposes its own Wi-Fi AP; do not assume it has already joined the home network.

1. With the controller powered, connect a phone to its existing WLED/SMLIGHT access point and open `http://4.3.2.1`, which the user already used successfully. If an installed firmware presents a different AP address, use that observed address rather than resetting the controller.
2. Open **Config → WiFi Setup**. Use **Scan**, if present, or enter the home's actual 2.4 GHz network name and password. `HENON-box` is only a likely name from earlier Pi configuration, not a guaranteed SSID; confirm it on the router. Enter the password in WLED, never in the Phoenix repository, issue tracker or example env file.
3. Keep **Static IP = 0.0.0.0** for DHCP. Set **mDNS address** to `wled-jukebox` (without `.local`). Keep a recovery access point: choose **AP opens = Disconnected**, if supported, and set a non-default AP password. Do not select **Never** during initial setup. Labels can differ slightly by firmware.
4. Select **Save & Connect**, allow about a minute, then reconnect the phone to the home Wi-Fi. Open `http://wled-jukebox.local`. If mDNS does not resolve, find the controller's assigned IP in the router's connected-device list or the WLED app. The earlier `4.3.2.1` is not its home-LAN address.
5. Reserve the assigned address for this controller in the router's DHCP settings. Do not guess a free static IP. The Pi and controller must be on the same reachable LAN, not an isolated guest network. The Pi may use Ethernet or home Wi-Fi; it must not need to join WLED's AP. Do not add Internet port forwarding.
6. From the Pi, test a read-only request before enabling integration:

   ```sh
   curl --fail --max-time 5 http://wled-jukebox.local/json/info
   ```

   If `.local` is unavailable on the Pi, replace the hostname with the actual reserved IP and retry. A valid JSON device-info response confirms HTTP reachability, not that the physical strip is on. Check the returned device identity before configuring writes.
7. Set the existing `JUKEBOX_WLED_URL` in `/etc/jukebox/jukebox.env` to the verified base URL. For example, `JUKEBOX_WLED_URL=http://wled-jukebox.local` is valid only after testing that name from the Pi; a DHCP-reserved IP is preferable when mDNS is unreliable. Do not append `/json/state`. Keep `JUKEBOX_STRIP_CONTROL` unchanged. Apply changes through the repository's documented deployment/restart procedure.

If joining fails, reconnect to the recovery AP and check SSID, password, 2.4 GHz availability and router isolation. Do not factory-reset, reflash or change LED hardware preferences to solve a network problem. Do not change the Pi's NetworkManager/watchdog configuration as part of this integration. The continuously powered 5 V controller should stay on the LAN during jukebox standby; only the 24 V strip supply is switched.

## Simulator and diagnostics

Add a fake transport to the existing simulator. Show palette source/resolved RGB values, requested mode, mapped effect, segment, power eligibility, latest send/acknowledgment/error and whether synchronization is disabled, pending, active or offline. Keep diagnostics free of credentials. Test palette changes without hardware.

Also show raw BPM, filtered/accepted BPM, confidence, age of the last accepted estimate, source (native/simulated), target/applied `sx` and tempo status: disabled, acquiring, following, holding, returning-to-baseline, static/unsupported or power-suppressed. Distinguish stale analysis from an unreachable WLED device. Do not label it beat-synchronized.

Reuse the existing audio simulator scenarios. Add deterministic slow/medium/fast tempo, a gradual ramp, jitter, half/double jumps, silence/low-confidence frames, analyzer-down, pause and track-change scenarios. Show the outgoing speed commands without requiring hardware.

Document who controls the strip while follow-theme is enabled: normal UI events intentionally update colors/modes, but manual WLED on/off must not be overridden by unrelated theme or tempo updates. Reuse logical on/off observations where available; no ordinary command may include an activation field. Offer disabling both follow flags for manual operation. Do not repeatedly overwrite manual effect choices from a tempo timer; suspend/re-evaluate the mapping when the observed effect changes. Do not introduce continuous high-rate polling.

## Tests and acceptance

- Three-color and single-color themes map correctly; malformed/oversized palette payloads are rejected or normalized safely. RGBW order stays logical, W=0.
- All four modes map correctly; unavailable effects fall back without upgrading firmware.
- Mode changes preserve active UI colors; palette-only changes preserve current effect, brightness and on/off.
- Mode changes compose the correct effect-specific speed; palette-only updates do not reset it. Speed-only updates contain no mode, color, intensity, brightness, preset, layout or activation fields.
- Mapping interpolation/clamping matches the table; within each moving effect's configured range, higher BPM gives non-decreasing speed. Calm/Solid produces no tempo updates.
- Reject zero, negative, non-finite/out-of-range BPM and invalid confidence. Never use simulated/fallback UI beats as real production tempo.
- Time-based smoothing gives equivalent results at different input frame rates. Brief jitter does not cause HTTP chatter; a sustained genuine tempo change is eventually accepted, including after a half/double candidate window.
- After confidence loss, holding expires even if invalid frames continue arriving. Stale input, pause, stop, track/session changes and analyzer restart cannot reuse an old track's tempo indefinitely. The baseline ramp reaches its exact endpoint and stops sending.
- Stable tempo produces no repeated identical requests. Ordinary speed writes are spaced by at least 500 ms; mode/wake initialization exceptions are explicit and tested. A stalled transport retains only the latest target and never accumulates a frame queue.
- Disabling tempo following preserves theme/mode following and returns to baseline only when allowed. Fully manual operation produces no automatic animation writes. A manually selected unsupported effect suspends tempo updates.
- Repeated identical palettes produce no extra requests; burst updates keep only the latest; at most one request is in flight.
- Theme/tempo changes while user-off/standby/unknown do not call the power daemon or turn on WLED. Continuous audio frames must not cause background animation requests while the strip is off.
- A wake event restores latest allowed state even if the WLED network connection never dropped.
- Race: slow on response followed by standby cannot re-enable the physical output; queued stale operations cannot replay after shutdown starts.
- Network errors/reboots do not block GPIO shutdown, buttons, Phoenix or audio. A fresh user-off wins over recovery work.
- Startup and hardware checks use the real installed effect list and current segment bounds; never change LED Preferences.
- Manual presets and existing configuration remain untouched.
- Hardware test on Pi: same broad hue family as screen, smooth transition, correct four modes, existing buttons and standby preserved. Record that perceived color matching is approximate, not calibrated.
- Hardware test with steady slow/medium/fast songs: motion speed broadly follows the detected tempo without strobing or visible jitter. Compare analyzer diagnostics with observed motion; do not promise one flash/cycle per beat. Record any mapping adjustments, tempo-detection errors and actual Pi CPU/network behavior.
- Verify Wi-Fi access and a read-only JSON request from the Pi, then standby/wake while the controller remains online. Neither a network loss nor tempo events may override the strip-off intent. No dependence on Internet access or the phone remaining connected to WLED's AP.

Use fake clocks for smoothing, expiry, retry and rate-limit tests; avoid narrow real-time timing assertions on the Pi 2. Keep hardware acceptance manual and report it as pending if only the Mac/simulator was tested.

## Deliverables

Implementation, automated tests with fake HTTP/power/audio adapters, simulator UI, updated repo documentation (including the manual Wi-Fi procedure), production env example and a short rollout/rollback procedure using `/home/jukebox/src/jukebox-app` and `/etc/jukebox/jukebox.env`. Keep timeouts/test windows reasonable for a Pi 2. State clearly what was tested locally versus on hardware. Disabling the new integration must leave existing strip on/off controls operational.

Document the exact analyzer fields/thresholds reused, transport ownership, mapping/timing defaults, configuration changes and any deviation from this specification. Include staged acceptance: confirm LAN connectivity, test palette/mode following, enable tempo following, then test off/standby/recovery races. Do not change the separately supplied manual preset pack: those presets remain usable with fixed speeds; tempo adaptation is runtime state, not repeated preset saves.

Reference docs:

- https://kno.wled.ge/interfaces/json-api/
- https://kno.wled.ge/features/presets/
- https://kno.wled.ge/features/effects/
- https://kno.wled.ge/features/palettes/
- https://kno.wled.ge/basics/getting-started/
- https://kno.wled.ge/features/settings/
- https://smlight.tech/manual/slwf-03/introduction/

Updated 2026-12-17: added tempo-following animation speed, analyzer reuse/filtering/fallback, coordinated rate limits, tests and home-Wi-Fi setup. This is a proposed implementation specification, not a report of deployed functionality.
