defmodule Jukebox.Hardware.Ambience.Core do
  @moduledoc """
  The decisions of `Jukebox.Hardware.Ambience`, without the process: what the
  strip should show, what WLED is believed to show, and which single request,
  if any, to send next.

  It is a pure state machine. `handle/3` takes an event and the time
  (milliseconds of a monotonic clock) and returns the new state with a list of
  effects for the process to carry out:

    * `{:send, ref, request}` - start this request; its outcome comes back as
      the event `{:result, ref, outcome}`
    * `{:cancel, ref}` - the request `ref` is no longer wanted; do not start
      it if it has not started yet (its outcome is still reported)
    * `{:wake_at, time | nil}` - always present, always last: call again with
      `:wake` at that time (replacing any earlier one), or not at all
    * `{:log, level, message}`

  Nothing here sleeps, reads a clock or sets a timer, so debounce, rate
  limits, retries and the tempo rules are tested with a made-up clock.

  ## What is composed, and from what

  Five things are kept apart, each owned elsewhere and only mirrored here:
  the animation style (`{:mode, style}`), the palette (`{:palette, palette}`),
  whether the strip is lit (`{:power, state, reason}`), the tempo
  (`{:frame, bpm, confidence}`, `{:playback, playing?, track}`) and the
  switches (`{:flags, map}`). `:refresh` asks the controller again what its
  firmware offers. Every request is built from all of them at the
  moment it is sent, so a palette update can never carry an old mode and a
  delayed request never replays an old speed.

  ## Kinds of request

    * `:activate` - the strip has just been lit: `"on": true` with the whole
      appearance. Only when this application switches the strip through its
      supply (`control: :power`); in WLED mode the strip button owns on/off.
    * `:off` - the strip was switched off or the jukebox went to standby:
      `{"on": false}`, so WLED stops rendering to a strip without power.
      Goes out at once, ahead of everything else.
    * `:mode` - effect, palette choice, intensity, speed and colours
    * `:palette` - colours only
    * `:speed` - `sx` only
    * `:probe`, `:observe` - read-only: what the firmware offers, and what the
      controller is doing (on/off, effect, uptime), every `observe_ms`

  Only `:activate` and `:off` ever contain `"on"`. No request contains
  `"bri"`, `"ps"`, `"psave"` or a segment's bounds.

  ## Limits

  One request at a time. Colour and mode changes wait `debounce_ms` after the
  last change; writes are `write_spacing_ms` apart (four per second); writes
  that carry a speed are `tempo_interval_ms` apart (two per second). After a
  failure nothing but `:off` is sent until the retry time (1, 2, 4, 8, then
  15 seconds), and what the failed request carried is no longer assumed to be
  on the controller.
  """

  alias Jukebox.Hardware.Ambience.{Effects, Tempo}
  alias Jukebox.Theme.Palette

  @backoff_ms [1_000, 2_000, 4_000, 8_000, 15_000]
  @skip_pause_ms 250
  @ramp_step_ms 100
  @log_limit 20
  @unknown %{fx: nil, pal: nil, ix: nil, col: nil, sx: nil}

  defstruct config: nil,
            flags: nil,
            mode: :calm,
            palette: nil,
            power: :unknown,
            power_reason: :not_read_yet,
            tempo: nil,
            track: nil,
            void_return: nil,
            device: nil,
            uptime: nil,
            observed: %{on: nil, fx: nil, at: nil},
            segment: :unknown,
            needs_probe?: true,
            needs_observe?: false,
            manual_fx: nil,
            on_acked: nil,
            applied: @unknown,
            speed_engaged?: false,
            in_flight: nil,
            attempts: 0,
            retry_at: nil,
            gave_up?: false,
            theme_dirty_at: nil,
            last_write_at: nil,
            last_speed_at: nil,
            last_observe_at: nil,
            seq: 0,
            log: [],
            last_sent: nil,
            last_ack: nil,
            last_error: nil,
            counts: %{sent: 0, acked: 0, failed: 0, skipped: 0}

  @type t :: %__MODULE__{}

  @type request :: %{
          kind: :probe | :observe | :off | :activate | :mode | :palette | :speed,
          payload: map() | nil,
          guard: :none | :lit,
          sets: map()
        }

  @doc """
  `config` holds what does not change while the process runs:

    * `:enabled?`, `:follow_theme?`, `:follow_tempo?` - the starting switches
    * `:control` - `:power` or `:wled`: who switches the strip on and off
    * `:segment_id`, `:transition_ms`, `:debounce_ms`, `:tempo_interval_ms`,
      `:min_sx_delta`
    * `:write_spacing_ms` (250), `:observe_ms` (30 000), `:backoff_ms` (the
      pauses after one, two, ... failures in a row; the last one repeats)
    * `:tempo` - options of `Jukebox.Hardware.Ambience.Tempo`
    * `:tempo_source` - `:native`, `:simulated`, `:disabled` or `:custom`, and
      `:tempo_usable?`, whether its estimates may drive the strip
  """
  @spec new(map()) :: t()
  def new(config) do
    config =
      Map.merge(
        %{
          enabled?: true,
          follow_theme?: true,
          follow_tempo?: true,
          control: :power,
          segment_id: 0,
          transition_ms: 1_500,
          debounce_ms: 250,
          tempo_interval_ms: 500,
          min_sx_delta: 3,
          write_spacing_ms: 250,
          observe_ms: 30_000,
          backoff_ms: @backoff_ms,
          tempo: [],
          tempo_source: :disabled,
          tempo_usable?: false
        },
        config
      )

    %__MODULE__{
      config: config,
      flags: Map.take(config, [:enabled?, :follow_theme?, :follow_tempo?]),
      palette: Palette.default(),
      tempo: Tempo.new(config.tempo)
    }
  end

  @doc "Applies one event and decides what to do next. See the module documentation."
  @spec handle(t(), term(), integer()) :: {t(), [tuple()]}
  def handle(%__MODULE__{} = state, event, now) do
    {state, effects} = apply_event(state, event, now)
    {state, planned} = plan(state, now)
    {state, effects ++ planned}
  end

  # -- events ------------------------------------------------------------------

  defp apply_event(%{mode: mode} = state, {:mode, mode}, _now), do: {state, []}

  defp apply_event(state, {:mode, mode}, now) do
    state = %{state | mode: mode, manual_fx: nil}
    # A return to the baseline that was under way belonged to the previous
    # effect: the new one starts from its own baseline, not from a number
    # computed for another effect.
    state =
      case Tempo.phase(state.tempo, now) do
        {:returning, _bpm, _fraction, since} -> %{state | void_return: since}
        _other -> state
      end

    {theme_dirty(state, now), []}
  end

  defp apply_event(state, {:palette, %Palette{} = palette}, now) do
    changed? = Palette.led_colors(palette) != Palette.led_colors(state.palette)
    state = %{state | palette: palette}
    {if(changed?, do: theme_dirty(state, now), else: state), []}
  end

  defp apply_event(%{power: power} = state, {:power, power, reason}, _now),
    do: {%{state | power_reason: reason}, []}

  defp apply_event(state, {:power, :lit, reason}, _now) do
    # Lit again: whatever the controller showed before is not assumed. The
    # whole appearance goes out, at once, and an earlier failure does not
    # delay it.
    {%{
       state
       | power: :lit,
         power_reason: reason,
         applied: @unknown,
         manual_fx: nil,
         observed: %{on: nil, fx: nil, at: nil},
         needs_observe?: not state.flags.follow_theme?,
         speed_engaged?: false,
         theme_dirty_at: nil
     }
     |> clear_retry(), []}
  end

  defp apply_event(state, {:power, power, reason}, _now) when power in [:dark, :unknown] do
    was_lit? = state.power == :lit
    state = %{state | power: power, power_reason: reason, theme_dirty_at: nil}
    # The switch-off must not wait behind the retry of an ordinary update.
    state = clear_retry(state)
    if was_lit?, do: cancel_in_flight(state), else: {state, []}
  end

  defp apply_event(state, {:frame, bpm, confidence}, now) do
    if state.config.tempo_usable?,
      do: {%{state | tempo: Tempo.observe(state.tempo, bpm, confidence, now)}, []},
      else: {state, []}
  end

  defp apply_event(state, {:playback, playing?, track}, now) do
    tempo = Tempo.set_playing(state.tempo, playing?, now)
    # A different track: its tempo has nothing to do with the previous one's.
    tempo = if track != state.track, do: Tempo.reset(tempo, now), else: tempo
    {%{state | tempo: tempo, track: track}, []}
  end

  defp apply_event(state, {:flags, changes}, _now) do
    flags = Map.merge(state.flags, Map.take(changes, [:enabled?, :follow_theme?, :follow_tempo?]))

    cond do
      flags == state.flags ->
        {state, []}

      active?(%{state | flags: flags}) and
        flags.enabled? == state.flags.enabled? and
          flags.follow_theme? == state.flags.follow_theme? ->
        # Only the tempo switch moved: colours and effect stay as they are.
        {%{state | flags: flags}, []}

      true ->
        state = %{
          state
          | flags: flags,
            applied: @unknown,
            on_acked: nil,
            manual_fx: nil,
            speed_engaged?: false,
            needs_observe?: true,
            theme_dirty_at: nil
        }

        state = clear_retry(state)
        if active?(state), do: {state, []}, else: cancel_in_flight(state)
    end
  end

  # Asked to look at the controller again (its firmware or segments changed).
  defp apply_event(state, :refresh, _now) do
    {clear_retry(%{state | device: nil, needs_probe?: true}), []}
  end

  defp apply_event(%{in_flight: %{ref: ref} = flight} = state, {:result, ref, outcome}, now) do
    result(%{state | in_flight: nil}, flight.request, outcome, now)
  end

  defp apply_event(state, _wake_or_stale, _now), do: {state, []}

  defp theme_dirty(%{flags: %{follow_theme?: true}} = state, now),
    do: %{state | theme_dirty_at: now}

  defp theme_dirty(state, _now), do: state

  defp cancel_in_flight(%{in_flight: %{ref: ref, request: %{guard: :lit}}} = state),
    do: {state, [{:cancel, ref}]}

  defp cancel_in_flight(state), do: {state, []}

  defp clear_retry(state), do: %{state | attempts: 0, retry_at: nil, gave_up?: false}

  # -- outcomes ----------------------------------------------------------------

  # Not sent at all (cancelled, or the strip was no longer lit when its turn
  # came): nothing changed on the controller. A short pause keeps a
  # disagreement between this state and the guard from spinning.
  defp result(state, request, {:skipped, reason}, now) do
    state = state |> record(request, {:skipped, reason}, now) |> count(:skipped)

    if state.power == :lit,
      do: {%{state | retry_at: max(state.retry_at || now, now + @skip_pause_ms)}, []},
      else: {state, []}
  end

  defp result(state, request, {:ok, reply}, now) do
    recovered? = state.attempts > 0
    before = state

    state =
      %{state | last_ack: %{kind: request.kind, at: now}}
      |> clear_retry()
      |> record(request, :ok, now)
      |> count(:acked)
      |> succeeded(request, reply, now)

    logs = if recovered?, do: [{:log, :info, "WLED answers again"}], else: []
    {state, logs ++ findings(before, state)}
  end

  # An ordinary update that failed after the strip was switched off will not
  # be tried again, so it must not hold back the switch-off either.
  defp result(%{power: power} = state, %{guard: :lit} = request, {:error, reason}, now)
       when power != :lit do
    state =
      %{state | last_error: %{kind: request.kind, reason: reason, at: now}, needs_observe?: true}
      |> record(request, {:error, reason}, now)
      |> count(:failed)
      |> forget(request.sets)

    {state, []}
  end

  defp result(state, request, {:error, reason}, now) do
    attempts = state.attempts + 1
    backoff = state.config.backoff_ms
    delay = Enum.at(backoff, attempts - 1, List.last(backoff))

    state =
      %{
        state
        | attempts: attempts,
          retry_at: now + delay,
          last_error: %{kind: request.kind, reason: reason, at: now},
          # After an outage the controller may have restarted: look before
          # writing again.
          needs_observe?: true
      }
      |> record(request, {:error, reason}, now)
      |> count(:failed)
      |> forget(request.sets)

    # Said once when it starts failing and once when the retries have reached
    # their slowest pace, never once per attempt.
    logs =
      cond do
        attempts == 1 ->
          [
            {:log, :warning,
             "WLED request failed (#{request.kind}: #{inspect(reason)}); retrying"}
          ]

        attempts == length(backoff) ->
          [
            {:log, :warning,
             "WLED still unreachable (#{inspect(reason)}); retrying every #{div(delay, 1000)} s"}
          ]

        true ->
          []
      end

    {state, logs}
  end

  defp succeeded(state, %{kind: :probe}, reply, now) do
    device = %{
      effects: reply.effects,
      palettes: reply.palettes,
      fxdata: reply[:fxdata],
      info: describe_info(reply.info)
    }

    observe(%{state | device: device, needs_probe?: false}, reply, now)
  end

  defp succeeded(state, %{kind: :observe}, reply, now), do: observe(state, reply, now)

  defp succeeded(state, %{sets: sets}, _reply, now) do
    {on, appearance} = Map.pop(sets, :on)

    state = %{
      state
      | applied: Map.merge(state.applied, appearance),
        on_acked: if(is_boolean(on), do: on, else: state.on_acked)
    }

    if is_map_key(appearance, :sx) and tempo_active?(state, now),
      do: %{state | speed_engaged?: true},
      else: state
  end

  # What a look at the controller turned up and the journal should say once.
  defp findings(before, state) do
    probed =
      if before.device == nil and state.device != nil do
        notes =
          for mode <- [:calm, :waves, :chase, :party],
              {effect, note} = Effects.resolve(mode, state.device),
              message = note || speed_note(effect, state.device),
              do: {:log, :warning, "style #{mode}: #{message}"}

        info = state.device.info
        [{:log, :info, "WLED #{info.version || "?"} \"#{info.name || "?"}\" answers"} | notes]
      else
        []
      end

    segment =
      if before.segment != :missing and state.segment == :missing do
        [
          {:log, :warning,
           "WLED has no segment #{state.config.segment_id}; colours and effects are not sent " <>
             "(JUKEBOX_WLED_SEGMENT_ID)"}
        ]
      else
        []
      end

    manual =
      if state.manual_fx != nil and state.manual_fx != before.manual_fx do
        [
          {:log, :info,
           "effect #{state.manual_fx} was selected in WLED; it is kept until the animation " <>
             "button is pressed or the strip is lit again"}
        ]
      else
        []
      end

    probed ++ segment ++ manual
  end

  defp speed_note(effect, device) do
    if effect.anchors != nil and not Effects.tempo?(effect, device),
      do: "the firmware says #{effect.name} has no speed setting; its speed stays fixed"
  end

  # A timeout does not say whether the request was applied, so what it carried
  # is unknown from here on and will be sent again.
  defp forget(state, sets) do
    {on, appearance} = Map.pop(sets, :on, :absent)

    %{
      state
      | applied:
          Map.merge(state.applied, Map.new(appearance, fn {key, _value} -> {key, nil} end)),
        on_acked: if(on == :absent, do: state.on_acked, else: nil)
    }
  end

  # What the controller says about itself: has it restarted, does the segment
  # exist, is it on, which effect runs.
  defp observe(state, %{info: info, state: wled}, now) do
    uptime = if is_number(info["uptime"]), do: info["uptime"]
    restarted? = restarted?(state.uptime, uptime, now)
    segment = segment(wled, state.config.segment_id)
    fx = if is_map(segment) and is_integer(segment["fx"]), do: segment["fx"]

    state = %{
      state
      | uptime: uptime && {uptime, now},
        segment: if(segment, do: :ok, else: :missing),
        observed: %{on: if(is_boolean(wled["on"]), do: wled["on"]), fx: fx, at: now},
        needs_observe?: false,
        last_observe_at: now
    }

    cond do
      restarted? ->
        # It booted into its own start-up state: nothing sent before holds,
        # and the firmware is asked again what it offers.
        %{
          state
          | applied: @unknown,
            on_acked: nil,
            manual_fx: nil,
            speed_engaged?: false,
            needs_probe?: true
        }

      manual_effect?(state, fx) ->
        # Someone chose another effect in WLED. It is theirs until the
        # animation button is pressed or the strip is lit again.
        %{
          state
          | manual_fx: fx,
            applied: %{state.applied | fx: fx, pal: nil, ix: nil, sx: nil},
            speed_engaged?: false
        }

      true ->
        state
    end
  end

  defp restarted?({before, at}, uptime, now) when is_number(uptime),
    do: uptime + 5 < before + (now - at) / 1000

  defp restarted?(_unknown, _uptime, _now), do: false

  defp manual_effect?(%{flags: %{follow_theme?: true}} = state, fx) when is_integer(fx) do
    case {state.manual_fx, state.applied.fx} do
      {nil, nil} -> false
      {nil, applied} -> fx != applied
      {manual, _applied} -> fx != manual
    end
  end

  defp manual_effect?(_state, _fx), do: false

  defp segment(%{"seg" => segments}, id) when is_list(segments) do
    Enum.find(segments, fn
      %{"id" => ^id} = segment -> segment_in_use?(segment)
      _other -> false
    end)
  end

  defp segment(_state, _id), do: nil

  # WLED keeps deleted segments in the list with a stop of 0.
  defp segment_in_use?(%{"stop" => stop}) when is_integer(stop), do: stop > 0
  defp segment_in_use?(_segment), do: true

  defp describe_info(info) when is_map(info) do
    %{
      name: printable(info["name"]),
      version: printable(info["ver"]),
      leds: get_in(info, ["leds", "count"]),
      rgbw?: get_in(info, ["leds", "rgbw"])
    }
  end

  defp describe_info(_other), do: %{name: nil, version: nil, leds: nil, rgbw?: nil}

  defp printable(value) when is_binary(value), do: String.slice(value, 0, 64)
  defp printable(_other), do: nil

  # -- planning ----------------------------------------------------------------

  defp plan(%{in_flight: %{}} = state, _now), do: {state, [{:wake_at, nil}]}

  defp plan(state, now) do
    if active?(state) do
      case next(state, now) do
        {:send, request} -> send_request(state, request, now)
        {:wait, at} -> {state, [{:wake_at, at}]}
        {:give_up, state} -> {state, [{:wake_at, nil}]}
        :idle -> {state, [{:wake_at, nil}]}
      end
    else
      {state, [{:wake_at, nil}]}
    end
  end

  defp send_request(state, request, now) do
    ref = state.seq + 1
    write? = request.kind not in [:probe, :observe]
    theme? = request.kind in [:activate, :mode, :palette]

    state = %{
      state
      | seq: ref,
        in_flight: %{ref: ref, request: request, at: now},
        last_sent: %{kind: request.kind, payload: request.payload, at: now},
        last_write_at: if(write?, do: now, else: state.last_write_at),
        last_speed_at: if(is_map_key(request.sets, :sx), do: now, else: state.last_speed_at),
        theme_dirty_at: if(theme?, do: nil, else: state.theme_dirty_at)
    }

    {count(state, :sent), [{:send, ref, request}, {:wake_at, nil}]}
  end

  defp next(%{power: :lit} = state, now), do: next_lit(state, now)

  defp next(%{power: :dark, config: %{control: :power}} = state, now)
       when state.on_acked != false do
    cond do
      state.gave_up? -> :idle
      # The strip has no power either way; after a few tries it is left alone.
      state.attempts >= length(state.config.backoff_ms) -> {:give_up, %{state | gave_up?: true}}
      waiting?(state, now) -> {:wait, state.retry_at}
      true -> {:send, off_request()}
    end
  end

  # Not lit and nothing to switch off. The firmware is still asked once what
  # it offers, so the diagnostics are complete before the first wake-up.
  defp next(state, now) do
    cond do
      not state.needs_probe? -> :idle
      state.gave_up? -> :idle
      state.attempts >= length(state.config.backoff_ms) -> {:give_up, %{state | gave_up?: true}}
      waiting?(state, now) -> {:wait, state.retry_at}
      true -> {:send, probe_request()}
    end
  end

  defp next_lit(state, now) do
    cond do
      waiting?(state, now) -> {:wait, state.retry_at}
      state.needs_probe? -> {:send, probe_request()}
      state.needs_observe? -> {:send, observe_request()}
      state.segment == :missing -> without_segment(state, now)
      true -> next_write(state, now)
    end
  end

  # Without the configured segment nothing about colours or effects is sent
  # (the layout is the user's), but the strip is still switched back on.
  defp without_segment(state, now) do
    if state.config.control == :power and state.on_acked != true,
      do: {:send, activate_request(state, nil, false)},
      else: wait_for_observation(state, now, [])
  end

  defp next_write(state, now) do
    desired = desired(state, now)
    owned? = state.flags.follow_theme?
    activate? = state.config.control == :power and state.on_acked != true

    mode? =
      owned? and state.manual_fx == nil and
        Map.take(state.applied, [:fx, :pal, :ix]) != Map.take(desired, [:fx, :pal, :ix])

    colours? = owned? and state.applied.col != desired.col
    speed? = speed_needed?(state, desired, now)

    speed_at =
      later(after_ms(state.last_speed_at, state.config.tempo_interval_ms), spacing(state))

    cond do
      activate? ->
        {:send, activate_request(state, desired, owned?)}

      mode? or colours? ->
        at = later(after_ms(state.theme_dirty_at, state.config.debounce_ms), spacing(state))

        cond do
          not due?(at, now) -> {:wait, at}
          mode? -> {:send, mode_request(state, desired)}
          true -> {:send, palette_request(state, desired, speed? and due?(speed_at, now))}
        end

      speed? and not due?(speed_at, now) ->
        {:wait, speed_at}

      speed? ->
        {:send, speed_request(state, desired)}

      true ->
        wait_for_observation(state, now, [
          ramp_step(state, speed_at, now),
          tempo_change(state, now)
        ])
    end
  end

  # Nothing to send now. Wake up for the next look at the controller, or
  # earlier when the tempo will change the wanted speed by itself.
  defp wait_for_observation(state, now, others) do
    observe_at = after_ms(state.last_observe_at, state.config.observe_ms)

    if due?(observe_at, now) do
      {:send, observe_request()}
    else
      {:wait, Enum.min([observe_at | Enum.reject(others, &is_nil/1)])}
    end
  end

  # While the speed walks back to its baseline it changes without any event.
  defp ramp_step(state, speed_at, now) do
    case tempo_phase(state, now) do
      {:returning, _bpm, _fraction, _since} -> later(speed_at, now + @ramp_step_ms)
      _other -> nil
    end
  end

  defp tempo_change(state, now) do
    if tempo_driven?(state), do: Tempo.next_change(state.tempo, now)
  end

  defp spacing(state), do: after_ms(state.last_write_at, state.config.write_spacing_ms)

  # Moments are readings of a monotonic clock, which may well be negative:
  # "never happened" is `nil`, not zero, and puts no limit on what follows.
  defp after_ms(nil, _delay), do: nil
  defp after_ms(at, delay), do: at + delay

  defp later(nil, other), do: other
  defp later(at, nil), do: at
  defp later(at, other), do: max(at, other)

  defp due?(nil, _now), do: true
  defp due?(at, now), do: at <= now

  defp waiting?(%{retry_at: nil}, _now), do: false
  defp waiting?(%{retry_at: at}, now), do: at > now

  @doc "False when nothing at all is to be sent: switched off, or both follow switches off."
  @spec active?(t()) :: boolean()
  def active?(%__MODULE__{flags: flags}) do
    flags.enabled? and (flags.follow_theme? or flags.follow_tempo?)
  end

  # -- what the strip should show ----------------------------------------------

  # The effect whose speed is ours to set: the one this application selected,
  # or, when the effect was chosen by hand, that effect if it is one of the
  # three moving ones. `nil` otherwise.
  defp speed_effect(%{flags: %{follow_theme?: true}, manual_fx: nil} = state) do
    {effect, _note} = resolved(state)
    effect
  end

  defp speed_effect(%{flags: %{follow_theme?: true}, manual_fx: fx}), do: Effects.by_fx(fx)
  defp speed_effect(state), do: Effects.by_fx(state.observed.fx)

  defp resolved(%{device: nil} = state), do: {Effects.for_mode(state.mode), nil}
  defp resolved(state), do: Effects.resolve(state.mode, state.device)

  defp desired(state, now) do
    {effect, _note} = resolved(state)
    speed_effect = speed_effect(state)

    %{
      fx: effect.fx,
      pal: effect.pal,
      ix: effect.ix,
      col: colours(state.palette),
      sx: speed_effect && round(speed_target(state, speed_effect, now))
    }
  end

  # Three slots, always: a palette with fewer colours repeats them, so no slot
  # keeps a colour of the previous palette.
  defp colours(palette) do
    case Palette.led_colors(palette) do
      [] -> nil
      list -> list |> Stream.cycle() |> Enum.take(3) |> Enum.map(fn {r, g, b} -> [r, g, b, 0] end)
    end
  end

  defp tempo_driven?(state) do
    effect = speed_effect(state)

    state.flags.follow_tempo? and state.config.tempo_usable? and effect != nil and
      Effects.tempo?(effect, state.device)
  end

  defp tempo_phase(state, now) do
    if tempo_driven?(state), do: Tempo.phase(state.tempo, now), else: :idle
  end

  defp tempo_active?(state, now) do
    match?({phase, _bpm} when phase in [:following, :holding], tempo_phase(state, now)) or
      match?({:returning, _bpm, _fraction, _since}, tempo_phase(state, now))
  end

  defp speed_target(state, effect, now) do
    case tempo_phase(state, now) do
      {phase, bpm} when phase in [:following, :holding] ->
        Effects.speed(effect, bpm)

      {:returning, bpm, fraction, since} when since != state.void_return ->
        from = Effects.speed(effect, bpm)
        from + (effect.baseline - from) * fraction

      _no_tempo ->
        effect.baseline * 1.0
    end
  end

  # A speed is sent when it moved by at least the configured step, and once
  # more, exactly, when it has come to rest on the baseline. A speed chosen by
  # hand is left alone until a tempo has actually been followed.
  defp speed_needed?(_state, %{sx: nil}, _now), do: false

  defp speed_needed?(state, %{sx: target}, now) do
    ours? = state.flags.follow_theme? and state.manual_fx == nil
    applied = state.applied.sx
    moving? = tempo_active?(state, now)

    cond do
      # The mode request carries the speed; nothing to add before it is known.
      ours? and state.applied.fx == nil -> false
      applied == target -> false
      applied == nil -> ours? or moving?
      not moving? -> ours? or state.speed_engaged?
      true -> abs(target - applied) >= state.config.min_sx_delta
    end
  end

  # -- requests ----------------------------------------------------------------

  defp probe_request, do: %{kind: :probe, payload: nil, guard: :none, sets: %{}}
  defp observe_request, do: %{kind: :observe, payload: nil, guard: :none, sets: %{}}

  defp off_request do
    %{kind: :off, payload: base(%{"on" => false}), guard: :none, sets: %{on: false}}
  end

  defp activate_request(state, desired, true = _owned?) do
    sets = appearance(desired)

    %{
      kind: :activate,
      payload: state |> payload(sets, true) |> Map.put("on", true),
      guard: :lit,
      sets: Map.put(sets, :on, true)
    }
  end

  # The effect and colours are not ours: only the logical switch comes back.
  defp activate_request(_state, _desired, false) do
    %{kind: :activate, payload: base(%{"on" => true}), guard: :lit, sets: %{on: true}}
  end

  defp mode_request(state, desired) do
    sets = appearance(desired)
    %{kind: :mode, payload: payload(state, sets, true), guard: :lit, sets: sets}
  end

  defp palette_request(state, desired, with_speed?) do
    sets = if with_speed?, do: %{col: desired.col, sx: desired.sx}, else: %{col: desired.col}
    %{kind: :palette, payload: payload(state, sets, true), guard: :lit, sets: sets}
  end

  defp speed_request(state, desired) do
    sets = %{sx: desired.sx}
    %{kind: :speed, payload: payload(state, sets, false), guard: :lit, sets: sets}
  end

  defp appearance(desired) do
    desired |> Map.take([:fx, :pal, :ix, :col, :sx]) |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  # `"udpn": {"nn": true}` keeps the change on this controller instead of
  # passing it to others it may be synchronised with. `"tt"` is a one-off
  # transition in tenths of a second; a speed has none, it is eased here.
  defp payload(state, sets, transition?) do
    segment =
      Map.new(sets, fn {key, value} -> {Atom.to_string(key), value} end)
      |> Map.put("id", state.config.segment_id)

    payload = base(%{"seg" => [segment]})

    if transition?,
      do: Map.put(payload, "tt", div(state.config.transition_ms + 50, 100)),
      else: payload
  end

  defp base(fields), do: Map.put(fields, "udpn", %{"nn" => true})

  # -- diagnostics -------------------------------------------------------------

  defp record(state, request, outcome, now) do
    entry = %{kind: request.kind, payload: request.payload, outcome: outcome, at: now}
    %{state | log: Enum.take([entry | state.log], @log_limit)}
  end

  defp count(state, key), do: %{state | counts: Map.update!(state.counts, key, &(&1 + 1))}

  @doc """
  Everything worth showing, as plain data: see
  `Jukebox.Hardware.Ambience.status/1`. Times are given as ages in
  milliseconds.
  """
  @spec status(t(), integer()) :: map()
  def status(%__MODULE__{} = state, now) do
    {effect, note} = resolved(state)

    %{
      sync: sync(state),
      flags: state.flags,
      control: state.config.control,
      power: %{state: state.power, reason: state.power_reason},
      palette: %{
        source: state.palette.source,
        key: state.palette.key,
        colors: Enum.map(state.palette.colors, fn {name, rgb} -> {name, Palette.hex(rgb)} end),
        strip: Enum.map(Palette.led_colors(state.palette), &Palette.hex/1)
      },
      mode: state.mode,
      effect: %{
        fx: effect.fx,
        name: effect.name,
        pal: effect.pal,
        ix: effect.ix,
        baseline: effect.baseline,
        note: note,
        manual_fx: state.manual_fx
      },
      segment: %{id: state.config.segment_id, status: state.segment},
      device: state.device && state.device.info,
      observed: %{
        on: state.observed.on,
        fx: state.observed.fx,
        age_ms: age(state.observed.at, now)
      },
      applied: Map.put(state.applied, :on, state.on_acked),
      tempo: tempo_status(state, now),
      pending?: state.in_flight != nil,
      retry_in_ms: if(waiting?(state, now), do: state.retry_at - now),
      last_sent: aged(state.last_sent, now),
      last_ack: aged(state.last_ack, now),
      last_error: aged(state.last_error, now),
      counts: state.counts,
      requests: Enum.map(state.log, &aged(&1, now))
    }
  end

  @doc """
  The few values whose change is worth announcing to whoever displays the
  status (the simulator), so that it is not told twenty times a second.
  """
  @spec signature(t(), integer()) :: term()
  def signature(%__MODULE__{} = state, now) do
    {sync(state), state.power, state.mode, state.palette.colors, state.flags, state.counts,
     state.manual_fx, state.segment, tempo_label(state, now)}
  end

  defp sync(state) do
    cond do
      not state.flags.enabled? -> :disabled
      not active?(state) -> :manual
      state.attempts > 0 -> :offline
      state.power != :lit -> :suppressed
      state.in_flight != nil or state.needs_probe? or state.needs_observe? -> :pending
      state.segment == :missing -> :segment_missing
      state.applied.fx == nil and state.flags.follow_theme? -> :pending
      true -> :active
    end
  end

  defp tempo_status(state, now) do
    effect = speed_effect(state)

    state.tempo
    |> Tempo.info(now)
    |> Map.merge(%{
      status: tempo_label(state, now),
      source: state.config.tempo_source,
      target_sx: effect && round(speed_target(state, effect, now)),
      applied_sx: state.applied.sx
    })
  end

  # disabled, power-suppressed, static (Solid, or an effect without a speed to
  # set), unsupported (an effect chosen by hand that has no mapping), or what
  # the tempo itself is doing.
  defp tempo_label(state, now) do
    effect = speed_effect(state)

    cond do
      not state.flags.enabled? or not state.flags.follow_tempo? -> :disabled
      not state.config.tempo_usable? -> :disabled
      state.power != :lit -> :power_suppressed
      effect == nil -> :unsupported
      not Effects.tempo?(effect, state.device) -> :static
      true -> phase_label(Tempo.phase(state.tempo, now))
    end
  end

  defp phase_label({:following, _bpm}), do: :following
  defp phase_label({:holding, _bpm}), do: :holding
  defp phase_label({:returning, _bpm, _fraction, _since}), do: :returning_to_baseline
  defp phase_label(_idle_or_acquiring), do: :acquiring

  defp aged(nil, _now), do: nil
  defp aged(%{at: at} = entry, now), do: entry |> Map.delete(:at) |> Map.put(:age_ms, now - at)

  defp age(nil, _now), do: nil
  defp age(at, now), do: now - at
end
