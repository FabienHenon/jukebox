# LED strip following the screen (WLED)

An optional integration: the RGBW strip shows the colour family of the screen,
an effect chosen by the animation button, and moves faster when the music is
faster. WLED renders the effects itself; the jukebox only tells it, over the
home network, which colours, which effect and which speed.

It is **off by default** (`JUKEBOX_WLED_AMBIENCE_ENABLED=false`) and has
**never run against the real controller or strip**. Everything in this guide
was verified on the development machine with a pretend controller; section 11
keeps the two apart, and section 9 is the order in which to try it on the
jukebox.

What it is not: the lights are not synchronised to the beats. A faster song
makes the effect run faster, nothing more. WLED's effect called "Bpm" pulses
on its own clock, and WLED's speed setting is a number from 0 to 255, not a
tempo.

- [1. What happens, and who decides what](#1-what-happens-and-who-decides-what)
- [2. Colours](#2-colours)
- [3. Animation styles and effects](#3-animation-styles-and-effects)
- [4. Tempo](#4-tempo)
- [5. What is sent to WLED, and when](#5-what-is-sent-to-wled-and-when)
- [6. Who controls the strip](#6-who-controls-the-strip)
- [7. Putting the controller on the home Wi-Fi](#7-putting-the-controller-on-the-home-wi-fi)
- [8. Configuration](#8-configuration)
- [9. Rollout, staged acceptance, rollback](#9-rollout-staged-acceptance-rollback)
- [10. Diagnostics](#10-diagnostics)
- [11. Tested, and still to test](#11-tested-and-still-to-test)
- [12. Where this differs from the specification](#12-where-this-differs-from-the-specification)

## 1. What happens, and who decides what

```text
artwork colours (computed by the kiosk's browser) ──► Jukebox.Theme ──────────┐
animation button ──► Jukebox.Animation ───────────────────────────────────────┤
native analyser ──► Jukebox.AudioAnalysis (tempo, confidence) ────────────────┤
Jukebox.Playback.Server (playing? which track?) ──────────────────────────────┼─► Jukebox.Hardware.Ambience
power controller's state ──► Jukebox.Hardware.Power.Monitor (is the strip lit?)┤        │ one request at a time,
strip button in WLED mode ──► Jukebox.Hardware.Lights (is WLED on?) ──────────┘        ▼ HTTP JSON, from the Pi
                                                                        WLED controller ──► strip
```

Each thing has one owner, and `Jukebox.Hardware.Ambience` owns none of them.
It only composes them into requests:

| What | Owner | Changed by |
| --- | --- | --- |
| animation style | `Jukebox.Animation` | the animation button |
| palette | `Jukebox.Theme` | the artwork on screen |
| strip supply (24 V) | the power controller | strip button (power mode), standby, shutdown |
| strip on/off in WLED | `Jukebox.Hardware.Lights` (WLED mode); `Ambience` (power mode, see section 5) | strip button, standby |
| tempo | `Jukebox.AudioAnalysis` (the native analyser) | the music |
| brightness of the strip | WLED | you, in WLED; **never sent by the jukebox** |
| LED type, colour order, white swap, GPIO16, pixel count, current limit, segments, presets, Wi-Fi | WLED | you, in WLED; never read for writing, never sent |

Nothing here talks to the power controller, writes a GPIO, opens the audio
device or touches Shairport Sync. No request goes from the browser to WLED:
they all leave from the Phoenix server on the Pi, to the one address in
`JUKEBOX_WLED_URL`. Nothing is stored: no database, no file. After a restart
of the service everything is read again and the strip is brought up to date
once.

## 2. Colours

The screen's colours come from the cover artwork, and they are extracted in
the kiosk's browser (the `ArtworkPalette` hook), not on the server. The same
numbers that tint the screen are reported to the server through the kiosk's
existing LiveView connection, so the artwork is never analysed twice:

- Only **the kiosk** is listened to: a connection from the jukebox itself
  (loopback address). A phone or a laptop looking at the page from the network
  (`JUKEBOX_BIND=0.0.0.0`) sees the display but cannot set the strip's
  colours. There is no reverse proxy on the jukebox; if one were added in
  front of Phoenix, every viewer would look local and this rule would have to
  be revisited.
- The report is validated on the server (`Jukebox.Theme.Palette`): named
  colours as hue, saturation and lightness, numbers only, clamped, at most
  eight entries. Anything else is dropped. A report for an artwork that is no
  longer on screen is dropped too.
- Without artwork, with an artwork that has no usable colour, or when no
  kiosk has reported within ten seconds, the palette is the screen's own
  default: lemon `#F7D96F`, sky `#93D5F4`, rose `#E967A1` (the values of
  `assets/css/jukebox.css`; a test fails if the two drift apart). Between two
  tracks the previous colours are kept for a second and a half instead of
  flashing through the defaults.

The screen has four colours (two plate colours, the accent and a softer
accent). The strip gets **three, always the same three and in the same order,
whatever the style**: primary (first plate), secondary (second plate), accent.
The fourth is kept in the palette (`Jukebox.Theme.get/0`) and not sent. A
palette with fewer colours repeats them so that no slot keeps a colour of the
previous artwork.

Colours are sent as `[R, G, B, 0]`: logical order, white channel always 0.
The byte order of the strip and the use of its white LED are WLED's settings
and stay there.

The values are the screen's pastel colours as they are. On LEDs they will
look more saturated and brighter than on the monitor: the match is "same
family of hues", by eye, not a calibration.

## 3. Animation styles and effects

One place holds the mapping: `Jukebox.Hardware.Ambience.Effects`.

| Style | WLED effect | `fx` | palette (`pal`) | speed without tempo (`sx`) | intensity (`ix`) |
| --- | --- | ---: | --- | ---: | ---: |
| `calm` | Solid | 0 | 0 (effect's own colours) | 40 | 128 |
| `waves` | Colorwaves | 67 | 4 (gradient of the segment's colours) | 45 | 128 |
| `chase` | Chase 3 | 54 | 0 | 70 | 110 |
| `party` | Bpm | 68 | 4 | 85 | 128 |

No style uses a fixed palette such as Rainbow: all four show the colours of
the screen. Solid shows the primary colour.

When the application first reaches the controller it reads the firmware's own
lists (`/json/eff`, `/json/pal`, and `/json/fxdata` where it exists). If an
effect is missing from that firmware (beyond the list, or a reserved slot),
or if palette 4 is missing, the style falls back to **Solid** and the
diagnostics say why. The firmware is never upgraded to make an effect appear.
After changing something in WLED (firmware, segments), ask for another look:
`Jukebox.Hardware.Ambience.refresh()` (section 10) or restart the service.

## 4. Tempo

### What is reused from the audio analysis

Nothing new listens to the sound. The strip uses the frames the native
analyser already publishes for the screen (`{:audio_frame, frame}` on the
`Jukebox.AudioAnalysis` topic), and of each frame only two fields:

| Reused | Value | Where it is set |
| --- | --- | --- |
| `bpm` | the analyser's tempo estimate, or none | native analyser |
| `confidence` | 0 to 1 | native analyser |
| confidence threshold | `0.45` | `AUDIO_BEAT_CONFIDENCE_THRESHOLD`, the same one the screen uses |
| freshness | 500 ms without a frame is stale | the analysis source's `stale_ms`, the rule of the native source |
| "music is playing" | a live session reporting `playing` | the same rule as the screen's beat (`JukeboxWeb.Presenter`) |

`level`, `bass`, `onset` and `beat_id` are not used: nothing flashes on a
beat. The accepted range is 40 to 240 BPM.

The tempo is followed only when the analysis is the real one
(`AUDIO_REACTIVE_ENABLED=true` with `AUDIO_REACTIVE_SOURCE=native`). With the
analysis off the effects simply keep their own speed. The made-up music of
`AUDIO_REACTIVE_SOURCE=simulated` drives the strip on a development machine
only; in production it is ignored for the strip and the diagnostics show the
tempo as `disabled`.

### From a tempo to a speed

| Effect | `sx` at 60 BPM | at 120 BPM | at 180 BPM |
| --- | ---: | ---: | ---: |
| Colorwaves | 25 | 45 | 75 |
| Chase 3 | 35 | 70 | 120 |
| Bpm | 45 | 85 | 140 |

A straight line between two columns, flat below 60 and above 180. The value
at 120 BPM is the effect's speed without tempo. Solid has no motion and never
gets a speed. These numbers are a first guess made without seeing the strip:
adjust them in `Jukebox.Hardware.Ambience.Effects` after watching it
(section 9, stage 3).

### How the estimate is filtered

`Jukebox.Hardware.Ambience.Tempo`, a pure module tested with a made-up clock:

- **Accepted** when music is playing, the tempo is a number from 40 to 240
  and the confidence reaches the threshold.
- **Averaged over time** (`JUKEBOX_WLED_TEMPO_SMOOTHING_MS`, 2 s), in a way
  that does not depend on how many frames per second arrive.
- **Jumps are doubted.** An estimate more than 25 % away from the last
  accepted one (typically the tracker flipping to half or double the tempo)
  is only believed once it has been repeated, within 10 %, for one second.
  A real change of tempo gets through a second later and is then eased in.
- **Lost tempo**: the speed is held for `JUKEBOX_WLED_TEMPO_HOLD_MS` (2 s)
  after the last accepted estimate, then eased back to the effect's own speed
  over `JUKEBOX_WLED_TEMPO_FALLBACK_MS` (3 s), ending exactly on it. Frames
  that keep arriving without a usable tempo do not extend the hold.
- **Pause, stop, another track, another session**: the tempo is dropped at
  once (no hold) and the next track starts from its own first estimate. A
  track is what the screen shows as one: title and artist.
- **Deadband**: a speed is sent only when it moved by at least
  `JUKEBOX_WLED_TEMPO_MIN_SX_DELTA` (3) steps, and at most once per
  `JUKEBOX_WLED_TEMPO_UPDATE_INTERVAL_MS` (500 ms).

## 5. What is sent to WLED, and when

Every request is a `POST /json/state` with a partial state, composed from the
current style, palette and tempo at the moment it leaves. Only these exist:

| Kind | When | Body |
| --- | --- | --- |
| mode | the style changed (or the whole look must be sent again) | `{"seg":[{"id":0,"fx":54,"pal":0,"ix":110,"sx":70,"col":[[R,G,B,0],[R,G,B,0],[R,G,B,0]]}],"tt":15,"udpn":{"nn":true}}` |
| palette | only the colours changed | `{"seg":[{"id":0,"col":[...]}],"tt":15,"udpn":{"nn":true}}` |
| speed | only the speed changed | `{"seg":[{"id":0,"sx":60}],"udpn":{"nn":true}}` |
| activate | the strip has just been lit (**power mode only**) | the mode body plus `"on":true` |
| off | the strip has just gone dark (**power mode only**) | `{"on":false,"udpn":{"nn":true}}` |

- `"tt"` is a one-off cross-fade, `JUKEBOX_WLED_TRANSITION_MS` in WLED's units
  of 100 ms. `"udpn":{"nn":true}` keeps the change on this controller.
- **Never sent**: `bri`, `ps`, `psave`, a playlist, a segment's start, stop or
  options, the toggle `"on":"t"`, and anything to `/json/cfg`. The client
  cannot read or write any path other than `/json/state`, `/json/info`,
  `/json/eff`, `/json/pal` and `/json/fxdata`.
- A speed request holds the speed and nothing else. A palette request never
  carries an effect, so it cannot undo a style, and the reverse.

### Only while the strip is lit

"Lit" is never deduced from WLED answering on the network: its controller is
powered at 5 V all the time, also when the strip's 24 V supply is cut.

- **`JUKEBOX_STRIP_CONTROL=power`**: the power controller's state must be
  fresh, the mode `awake`, and the strip output applied. Anything else, an
  unreadable state included, and nothing is sent.
  When the strip goes dark (strip button, standby, shutdown) WLED is told
  `{"on":false}` once, so it stops rendering to a strip without power. When
  the strip is lit again it is told `"on":true` together with the current
  look. These are the only two moments a request contains `"on"`; a new
  track, colour or tempo never does.
- **`JUKEBOX_STRIP_CONTROL=wled`**: as above, and the strip button's process
  must have confirmed that WLED is on. Here the ambience **never** sends
  `"on"`. With the ambience enabled, the strip button's process switches a
  lit strip off in WLED when a standby or shutdown begins and back on at the
  wake-up (before, it only restored it at the wake-up).

While the strip is dark nothing is queued: track changes, colours and tempo
are simply not sent, and the wake-up sends the look of that moment, once.
The controller is not even polled.

The switch-off of the supply itself never waits for WLED: that is the power
controller's job, done whether or not WLED answers. If the `off` request
cannot be delivered it is retried four times and then dropped.

### Limits

| Limit | Value |
| --- | --- |
| requests to WLED in flight, whoever asks (ambience and strip button) | one |
| colours or style stable before they are sent | `JUKEBOX_WLED_DEBOUNCE_MS` (250 ms) |
| ordinary writes | at most four per second |
| writes carrying a speed | at most one per `JUKEBOX_WLED_TEMPO_UPDATE_INTERVAL_MS` (500 ms) |
| one request, in all | `JUKEBOX_WLED_TIMEOUT_MS` (1500 ms) |
| after a failure | retried after 1, 2, 4, 8, then every 15 s |
| looking at the controller (`GET /json/info` and `/json/state`) | every 30 s while lit, never faster |

Changes that arrive while a request is on its way are not queued one by one:
when the answer comes, one request is composed from the newest state. The
same holds after an outage. A failure is logged once when it starts and once
when the retries reach their slowest pace, not on every attempt. `off` and
`activate` are not held back by the debounce, by the spacing or by a retry
that is waiting.

A request that is still waiting its turn when the strip goes dark is not
started. One that was already on its way is followed by `off` as soon as it
answers, whatever it answered.

## 6. Who controls the strip

With the ambience on, the jukebox sets the colours, the effect and its speed
on **one segment** (`JUKEBOX_WLED_SEGMENT_ID`). What you do in WLED's own
interface, or with your presets, is treated like this:

| You do, in WLED | The jukebox |
| --- | --- |
| change the brightness | never touches it |
| switch the strip off | does not switch it back on. In power mode it stays off until the strip is next lit (strip button, wake-up); colours still arrive and light nothing |
| choose another effect, or a preset with another effect | notices within 30 s, keeps **your** effect and stops sending effect and speed. Colours still follow the screen. Pressing the animation button, or lighting the strip again, gives the effect back to the jukebox |
| choose Colorwaves, Chase 3 or Bpm by hand | keeps it, and its speed follows the tempo with the table of section 4 |
| change the colours | they stay until the screen's palette next changes (not noticed otherwise) |
| edit or save presets, change LED settings, segments, Wi-Fi | nothing; none of these is ever written. If the segment is removed, nothing about colours or effects is sent and the diagnostics say `segment_missing` |

Your preset pack is untouched and stays usable, with the speeds saved in it.
The tempo-driven speed is a running value, never saved to a preset.

For fully manual operation, with the strip button still working:

- for a while: `Jukebox.Hardware.Ambience.set(:enabled, false)` (section 10),
  until the service restarts;
- for good: `JUKEBOX_WLED_AMBIENCE_ENABLED=false`, or both
  `JUKEBOX_WLED_FOLLOW_THEME=false` and `JUKEBOX_WLED_FOLLOW_TEMPO=false`.

The two halves are separate:

- `JUKEBOX_WLED_FOLLOW_TEMPO=false`: colours and effects follow the screen,
  each effect at its own speed. No request is ever caused by the audio.
- `JUKEBOX_WLED_FOLLOW_THEME=false` (tempo still on): colours and effect are
  yours. The speed follows the tempo only if the effect you chose is
  Colorwaves, Chase 3 or Bpm; otherwise nothing is sent and the diagnostics
  show the tempo as `unsupported`. A speed you set by hand is left alone
  until a tempo has actually been followed; when that tempo is lost the speed
  returns to the table's value for the effect, not to yours.

## 7. Putting the controller on the home Wi-Fi

A manual prerequisite, done by you, once. Nothing in the application does any
of this. The controller currently offers its own Wi-Fi access point; do not
assume it has already joined the home network.

1. With the controller powered, connect a phone to its WLED/SMLIGHT access
   point and open `http://4.3.2.1` (the address that already worked). If the
   installed firmware shows another access-point address, use the one you
   observe; do not reset the controller.
2. Open **Config → WiFi Setup**. Use **Scan** if there is one, or type the
   name of the home's 2.4 GHz network and its password. `HENON-box` is only a
   likely name from an earlier configuration of the Pi: check the real one on
   the router. **The password goes into WLED and nowhere else**: not into this
   repository, not into an issue, not into `jukebox.env`.
3. Leave **Static IP** at `0.0.0.0` (DHCP). Set **mDNS address** to
   `wled-jukebox` (without `.local`). Keep a way back in: for **AP opens**
   choose **Disconnected** if the firmware offers it, and give the access
   point a password that is not the default one. Do not choose **Never**
   during this first setup. The labels differ a little between firmwares.
4. Press **Save & Connect**, wait about a minute, put the phone back on the
   home Wi-Fi and open `http://wled-jukebox.local`. If that name does not
   resolve, look for the controller in the router's list of connected devices
   or in the WLED app. `4.3.2.1` is not its address on the home network.
5. In the router, **reserve** the address the controller was given (DHCP
   reservation). Do not invent a static address. The Pi and the controller
   must be on the same network and able to reach each other: not a guest
   network with isolation. The Pi may be on Ethernet or on the home Wi-Fi; it
   must never need to join WLED's access point. Do not forward any port from
   the Internet to the controller.
6. From the Pi, try a read-only request before enabling anything:

   ```sh
   curl --fail --max-time 5 http://wled-jukebox.local/json/info
   ```

   If `.local` names do not resolve on the Pi, use the reserved address
   instead. A JSON answer describing the device proves that HTTP works, not
   that the strip is lit. Check that the name and LED count in the answer are
   this controller's before configuring anything that writes.
7. Put the verified base address in `/etc/jukebox/jukebox.env`:
   `JUKEBOX_WLED_URL=http://wled-jukebox.local` only if that name was tested
   from the Pi; the reserved address is the better choice where mDNS is
   unreliable. No path: not `/json/state`. Leave `JUKEBOX_STRIP_CONTROL` as it
   is. Then follow section 9.

If joining fails: reconnect to the controller's access point and check the
network name, the password, that the network is 2.4 GHz, and the router's
isolation settings. Do not factory-reset, reflash, or change the LED
preferences to solve a network problem. Do not change the Pi's
NetworkManager or watchdog configuration for this. The controller, powered at
5 V all the time, should stay on the network during the jukebox's standby:
only the strip's 24 V supply is switched.

## 8. Configuration

Read when `jukebox.service` starts, like the other hardware settings
([physical-controls.md](physical-controls.md#7-environment-reference)): a value
that cannot be used disables this integration, and only it, with an
`[hardware] configuration error, subsystem disabled - ambience: …` line in
the journal. It is
never replaced by a guess. When `JUKEBOX_WLED_AMBIENCE_ENABLED` is not true
the other values are not even checked.

| Variable | Default | Accepted | Meaning |
| --- | --- | --- | --- |
| `JUKEBOX_WLED_AMBIENCE_ENABLED` | `false` | `true`/`false` | master switch |
| `JUKEBOX_WLED_URL` | empty | `http://host` or `https://host`, optional port, no path | the controller; required when enabled. Shared with the strip button's WLED mode |
| `JUKEBOX_STRIP_CONTROL` | `power` | `power`, `wled` | existing setting, **not changed by this integration**; decides who says on and off (section 5) |
| `JUKEBOX_WLED_FOLLOW_THEME` | `true` | `true`/`false` | colours and effect |
| `JUKEBOX_WLED_FOLLOW_TEMPO` | `true` | `true`/`false` | speed |
| `JUKEBOX_WLED_SEGMENT_ID` | `0` | 0 to 31 | the segment that holds the strip |
| `JUKEBOX_WLED_TRANSITION_MS` | `1500` | 0 to 10000 | cross-fade of a colour or effect change, rounded to 100 ms |
| `JUKEBOX_WLED_DEBOUNCE_MS` | `250` | 0 to 5000 | how long a change must be stable |
| `JUKEBOX_WLED_TIMEOUT_MS` | `1500` | 200 to 5000 | longest one request may take |
| `JUKEBOX_WLED_TEMPO_UPDATE_INTERVAL_MS` | `500` | 500 to 10000 | least time between two speeds |
| `JUKEBOX_WLED_TEMPO_SMOOTHING_MS` | `2000` | 1 to 60000 | averaging time of the tempo |
| `JUKEBOX_WLED_TEMPO_HOLD_MS` | `2000` | 0 to 60000 | speed kept after the tempo is lost |
| `JUKEBOX_WLED_TEMPO_FALLBACK_MS` | `3000` | 1 to 60000 | return to the effect's own speed |
| `JUKEBOX_WLED_TEMPO_MIN_SX_DELTA` | `3` | 1 to 255 | smallest change of speed worth sending |

There is no brightness setting and no brightness cap: the strip's brightness
is whatever WLED is set to, and its current limit is WLED's own. Nothing here
is an electrical protection.

The address comes from this file only. No page of the application accepts an
address, and credentials written into it (`http://user:pass@…`) are removed
from every status and log.

## 9. Rollout, staged acceptance, rollback

Nothing is deployed automatically. On the Pi, with the sources in
`/home/jukebox/src/jukebox-app`, the release in `/opt/jukebox` and the
environment in `/etc/jukebox/jukebox.env`.

### Install the new version, still switched off

```sh
sudo cp -p /etc/jukebox/jukebox.env /etc/jukebox/jukebox.env.before-wled-ambience

# after copying the updated sources to /home/jukebox/src/jukebox-app
# (and priv/static built on the Mac, as for every update):
cd /home/jukebox/src/jukebox-app
export MIX_ENV=prod
mix deps.get --only prod
mix compile
mix release --overwrite
sudo systemctl stop jukebox
sudo rsync -a --delete _build/prod/rel/jukebox/ /opt/jukebox/
sudo chown -R jukebox:jukebox /opt/jukebox
sudo systemctl start jukebox
```

Do not replace `/etc/jukebox/jukebox.env` with the example file. Add the new
block from `ops/jukebox.env.example` ("LED strip follows the screen") to it
and leave `JUKEBOX_WLED_AMBIENCE_ENABLED=false`. Check that everything that
worked before still does: display, music, buttons, strip button, standby.
With the switch off, the only difference from the previous version is that
this code is present.

### Stage 1: the network

Section 7, up to the `curl` from the Pi. Set `JUKEBOX_WLED_URL`. Still
disabled.

### Stage 2: colours and styles, without tempo

In `/etc/jukebox/jukebox.env`:

```sh
JUKEBOX_WLED_AMBIENCE_ENABLED=true
JUKEBOX_WLED_FOLLOW_THEME=true
JUKEBOX_WLED_FOLLOW_TEMPO=false
```

`sudo systemctl restart jukebox`, then the status of section 10: `sync`
should be `active`, `device` should name your controller, and each style's
`effect.note` should be empty. Then, by eye:

- [ ] the strip takes the colour family of the cover, and follows a track
      change with a smooth fade
- [ ] without artwork: lemon, sky and rose
- [ ] the animation button gives Solid, Colorwaves, Chase 3 and Bpm in turn,
      in the screen's colours
- [ ] WLED's brightness is what you set, before and after
- [ ] your presets still load and are unchanged (after loading one, the
      jukebox keeps its effect: section 6)

### Stage 3: tempo

Needs the native audio analysis working
([audio-reactive-setup.md](audio-reactive-setup.md)). Set
`JUKEBOX_WLED_FOLLOW_TEMPO=true`, restart.

- [ ] a slow, a medium and a fast song: the motion is broadly slower and
      faster, without strobing or visible jitter
- [ ] compare `tempo.raw_bpm`, `tempo.filtered_bpm` and `tempo.applied_sx`
      (section 10) with what the strip does; note where the tracker is wrong
- [ ] pause: the effect eases back to its own speed within a few seconds
- [ ] adjust the table of section 4 if a style is too nervous or too lazy
- [ ] `top` on the Pi with everything on; no audio glitch

### Stage 4: off, standby, recovery

- [ ] strip button off, then several track changes: the strip stays dark;
      on again: the current colours, at once
- [ ] standby during a song: the strip goes dark and stays dark through
      track changes; wake-up: current colours and style, once
- [ ] shutdown: nothing lights during the shutdown
- [ ] unplug the controller's 5 V (or block it on the router) during a song:
      display, music, buttons and standby are unaffected; `sync` shows
      `offline`; plugged back, the strip catches up within 15 s
- [ ] switch the strip off in WLED's interface: it is not switched back on by
      a track change
- [ ] with the router's Internet link down, and with the phone off WLED's
      access point: all of the above still works

### Roll back

At any time, without reinstalling anything:

```sh
sudo sed -i 's/^JUKEBOX_WLED_AMBIENCE_ENABLED=.*/JUKEBOX_WLED_AMBIENCE_ENABLED=false/' /etc/jukebox/jukebox.env
sudo systemctl restart jukebox
```

or put the saved file back
(`sudo cp -p /etc/jukebox/jukebox.env.before-wled-ambience /etc/jukebox/jukebox.env`).
The strip button, the standby and the power controller behave as before. The
strip keeps the last colours and effect it was given until you choose
something else in WLED or load a preset; nothing was saved on the controller,
so its own start-up preset is what it shows after its next power cycle.

To stop it immediately without a restart, see `set(:enabled, false)` below.

## 10. Diagnostics

```sh
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc \
  'IO.inspect(Jukebox.Hardware.Ambience.status(), limit: :infinity, pretty: true)'
```

(also under `ambience` in `Jukebox.Hardware.status()`). No address with
credentials, no secret.

| Field | Meaning |
| --- | --- |
| `sync` | `disabled`; `manual` (both follow switches off); `suppressed` (the strip is not lit: nothing is sent); `pending`; `active`; `offline` (WLED does not answer, `retry_in_ms` says when it is tried again); `segment_missing` |
| `configuration`, `errors` | `enabled`, or why not |
| `power` | `lit`, `dark` or `unknown`, and the reason (`standby`, `strip_off`, `stale`, `waiting_for_wled`, …) |
| `palette` | `source` (`artwork` or `default`), every colour, and `strip`: the three that are sent |
| `mode`, `effect` | the style and the effect it maps to; `note` when the firmware lacks it; `manual_fx` when an effect was chosen by hand |
| `segment`, `device` | the segment and whether it exists; the controller's name, version and LED count |
| `observed` | what WLED last reported (on, effect) and how long ago |
| `applied` | what WLED is believed to show (acknowledged requests) |
| `tempo.status` | `disabled`, `acquiring`, `following`, `holding`, `returning_to_baseline`, `static` (Solid, or an effect without a speed), `unsupported` (an effect chosen by hand that has no table), `power_suppressed` |
| `tempo.*` | `source` (`native`/`simulated`), `raw_bpm`, `filtered_bpm`, `confidence` and `threshold`, `accepted_age_ms`, `frames_stale?`, `target_sx`, `applied_sx` |
| `last_sent`, `last_ack`, `last_error`, `requests`, `counts` | the latest requests with their bodies and outcomes |

`tempo.frames_stale?` true with `sync: active` is the analyser not sending;
`sync: offline` is WLED not answering. They are independent.

Switches, kept in memory until the service restarts:

```sh
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc 'Jukebox.Hardware.Ambience.set(:follow_tempo, false)'
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc 'Jukebox.Hardware.Ambience.set(:enabled, false)'
sudo -H -u jukebox /opt/jukebox/bin/jukebox rpc 'Jukebox.Hardware.Ambience.refresh()'
```

`refresh` reads the firmware's lists and the segments again; it writes
nothing.

| Symptom | Look at |
| --- | --- |
| nothing happens | `configuration` and `errors`; then `sync`: `suppressed` with `power.reason` says why the strip is considered dark |
| `offline` | `last_error.reason`: `:unreachable` (address, Wi-Fi, isolation), `:timeout`, `{:http_status, n}`. Try the `curl` of section 7 from the Pi |
| the colours are always the default ones | `palette.source`: the kiosk's browser is the one that reports them; check that Chromium shows the page and connects to `127.0.0.1` |
| a style shows a single still colour | `effect.note`: that effect or palette 4 is not in this firmware |
| the effect ignores the animation button | `effect.manual_fx`: an effect was chosen in WLED; press the animation button |
| the speed never moves | `tempo.status`: `disabled` (analysis off, or not the native one), `acquiring` (no confident tempo; compare `confidence` and `threshold`), `static`, `unsupported` |
| `segment_missing` | `JUKEBOX_WLED_SEGMENT_ID` against WLED's segments, then `refresh()` |
| journal | `journalctl -u jukebox | grep ambience` |

In development, `/dev/simulator` has an **LED strip (WLED)** card showing all
of this live against a pretend controller, which can be made unreachable,
slow, restarted or changed by hand, and whose firmware can lack an effect.
The audio card next to it offers a steady beat at seven tempos, a drifting
tempo, a wobbling one, half/double jumps, a tempo the analyser is unsure of,
free tempo, silence and no analyser; pause and track changes are the
simulator's usual playback controls.

## 11. Tested, and still to test

### A. Verified automatically on the development machine (macOS, no hardware)

`mix test`, with a pretend WLED controller behind the real HTTP client, the
simulated power controller, made-up analysis frames and, for every timing
rule, a made-up clock (no test waits for a debounce or a retry):

- palette: one, two, three and four colours; order and white always 0;
  malformed and oversized reports refused; reports for another artwork
  refused; only a loopback connection is listened to; defaults equal to the
  CSS
- the four styles and their effects; fallback to Solid for a missing effect,
  a reserved slot, a missing palette
- bodies: a palette request has no effect, brightness, preset or `on`; a
  mode request carries the right speed and the current colours; a speed
  request holds the speed only; no request has `bri`, `ps`, `psave` or
  segment bounds; `on` appears in `activate` and `off` only
- speed: the table, interpolation and clamping, never decreasing with the
  tempo; Solid never updated; rejected estimates (missing, out of range,
  unsure, malformed); the simulated analyser ignored outside development
- filter: same result at different frame rates; jitter and half/double flips
  cause no request; a lasting change accepted after a second; hold, then a
  return that ends exactly on the baseline and stops; hold not extended by
  unusable frames; pause, track change and gaps
- limits: identical states not sent twice; bursts become one request; one
  request at a time, also with the strip button's calls on the shared queue;
  speeds at least 500 ms apart; retries at 1, 2, 4, 8, 15 s; two log lines per
  outage; only the newest state sent on recovery
- power: nothing while off, in standby or unknown (not even polling, and no
  call to the power controller ever); wake-up sends the current look once; a
  slow `on` overtaken by standby ends dark in all three outcomes; a waiting
  request is not started after standby; `off` not delayed by retries
- WLED mode: no `on` from the ambience; strip button off and on; standby and
  wake-up through the strip button's process
- controller: restart detected and brought up to date; an effect chosen by
  hand kept; missing segment; WLED switched off by hand not switched on
- switches, at start and while running; invalid configuration; the example
  environment file; the simulator card

In a real browser (headless Chrome driving `/dev/simulator`, whose preview
frame is the kiosk page): the kiosk reported the colours of each demo cover
and the pretend controller received them; the speed followed the simulated
tempo with requests 500 ms apart and returned to exactly the baseline when the
confidence dropped; standby sent `off` and then nothing through a track
change; the wake-up sent the newest look once; an unreachable controller
showed `offline` and was caught up with one request; the three switches. This
is where the colour report of the browser-side hook was exercised: it has no
automated test of its own.

### B. Not done: everything on the jukebox

Treat every line as pending:

- [ ] the controller joins the home Wi-Fi and answers the Pi (section 7)
- [ ] the real firmware's lists: effects 54, 67 and 68 and palette 4 are
      what this guide says (names are shown in `effect` and in the journal at
      start), and what `/json/fxdata` says about their speed
- [ ] a request naming only a segment's `id` leaves its bounds alone on this
      firmware, and `"tt"` gives a 1.5 s fade (both taken from WLED's
      documentation, not observed)
- [ ] colours: same family as the screen (approximate, not calibrated);
      whether the pastel values want more saturation on LEDs
- [ ] the four styles, and the speeds of section 4 with real music
- [ ] stages 2, 3 and 4 of section 9, including the races with a real,
      slower network
- [ ] `JUKEBOX_STRIP_CONTROL=wled`, if used: the strip switched off in WLED
      at standby and restored at wake-up
- [ ] the Pi 2's CPU and memory, and the ESP's behaviour with two speed
      requests per second (HTTP connections are reused by the client; whether
      the controller keeps them open is not known)
- [ ] that the kiosk's Chromium reports the palette (it must reach Phoenix
      on a loopback address)

## 12. Where this differs from the specification

- **Environment names**: adopted as proposed. `JUKEBOX_WLED_TIMEOUT_MS` is
  capped at 5000 so one request can never hold the shared queue for long.
- **Synchronisation states**: besides disabled, pending, active and offline
  there are `suppressed` (strip not lit), `manual` (both follow switches off)
  and `segment_missing`.
- **Priority of `off`**: the shared queue has no priorities. The coordinator
  keeps at most one request of its own in it, calls off one that has not
  started, and sends `off` first when the current one answers, ahead of the
  debounce, the spacing and any retry.
- **Power mode sends `on`**: in power mode the ambience sends `{"on":false}`
  when the strip goes dark and `"on":true` when it is lit again, because the
  controller stays powered and would otherwise render to a dark strip and
  come back in an unknown state. Ordinary updates never contain `on`. In
  WLED mode on/off stays entirely with the strip button's process.
- **Manual changes are noticed by a slow look**, every 30 s while lit (two
  small `GET`s). There was no existing subscription to WLED's state to reuse.
- **Track boundary** is a change of title or artist, as on the screen. A
  burst of metadata at a track change may reset the tempo twice; harmless.
- **After an accepted jump** the tempo is eased towards the new value (the
  same averaging) instead of stepping.
- **Palette**: the kiosk reports hue, saturation and lightness; the strip gets
  the screen's values unchanged. The previous palette is kept 1.5 s between
  tracks, and the defaults apply when no kiosk reports within 10 s.
- **Theme off, tempo on**: when the followed tempo is lost the speed returns
  to this guide's baseline for the effect, not to the speed set by hand
  before (which is not read back).
- **No brightness handling at all**: no default brightness, no cap.
