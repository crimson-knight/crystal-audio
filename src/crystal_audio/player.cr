{% if flag?(:android) %}

# Android Player — delegates to AAudioPlayer for multi-track playback.

module CrystalAudio
  class Player
    MAX_TRACKS = 16

    getter master_volume : Float32
    getter? playing : Bool

    @backend : AAudioPlayer

    def initialize
      @backend = AAudioPlayer.new
      @master_volume = 1.0_f32
      @playing = false
    end

    def add_track(path : String, volume : Float32 = 1.0_f32) : Int32
      @backend.add_track(path, volume)
    end

    # Per-track completion callback. No-op on Android for now (the AAudio backend
    # does not yet surface per-track end-of-file); present so consumer code that
    # registers a completion handler compiles cross-platform.
    def on_track_finished(&block : Int32 -> Nil)
      # AAudioPlayer does not report per-track completion yet; intentionally a no-op.
    end

    def volume(track index : Int32, level : Float32)
      @backend.volume(track: index, level: level)
    end

    def master_volume=(level : Float32)
      @master_volume = level.clamp(0.0_f32, 1.0_f32)
      @backend.master_volume = @master_volume
    end

    def play
      return if @playing
      @backend.play
      @playing = true
    end

    def pause
      return unless @playing
      @backend.pause
      @playing = false
    end

    def resume
      return if @playing
      @backend.resume
      @playing = true
    end

    def stop
      @backend.stop
      @playing = false
    end

    def track_count : Int32
      @backend.track_count
    end
  end
end

{% elsif flag?(:darwin) %}

# Multi-track audio player (macOS / iOS).
#
# Layers multiple audio tracks for simultaneous playback with:
#   - Per-track volume control
#   - Master volume control
#   - Synchronized play/pause/stop across all tracks
#   - AVAudioFile scheduling for each track
#
# Example:
#   player = CrystalAudio::Player.new
#   player.add_track("/music/drums.wav")
#   player.add_track("/music/bass.wav")
#   player.volume(track: 1, level: 0.8)
#   player.master_volume = 0.9
#   player.play
#   sleep 30.seconds
#   player.stop

module CrystalAudio
  class Player
    MAX_TRACKS = 16

    # Offset in seconds for synchronized start (gives all nodes time to prepare).
    SYNC_OFFSET = 0.1

    getter master_volume : Float32
    getter? playing : Bool

    @engine  : AudioEngine
    @mixer   : AudioMixerNode
    @tracks  : Array(Track)
    @loop_buffers : Hash(Int32, LibObjC::Id)

    struct Track
      getter path    : String
      getter node    : AudioPlayerNode
      getter file    : AVAudioFile
      getter volume  : Float32
      getter? loop   : Bool

      def initialize(@path, @node, @file, @volume = 1.0_f32, @loop = false)
      end
    end

    def initialize
      @engine = AudioEngine.new
      @mixer = AudioMixerNode.new(@engine.main_mixer_node)
      @tracks = Array(Track).new(MAX_TRACKS)
      @master_volume = 1.0_f32
      @playing = false
      # Looping tracks schedule an AVAudioPCMBuffer (scheduleBuffer .loops);
      # keep a reference per track index so the buffer outlives the schedule.
      @loop_buffers = {} of Int32 => LibObjC::Id
      # Set true around stop/pause/remove_track so the completion handler can
      # tell a genuine end-of-file from an explicit teardown (AVAudioPlayerNode
      # fires the handler on stop too).
      @stopping = false
      # GC roots for the per-track completion callbacks (boxed Procs). Without a
      # live reference the GC would collect them and the native completion
      # handler would call into freed memory.
      @completion_boxes = [] of Pointer(Void)
    end

    # AVAudioPlayerNodeCompletionCallbackType the completion handler fires on.
    # Defaults to DataPlayedBack: fires when the audio is genuinely heard at the
    # output, and (importantly) does NOT fire on stop — the correct signal for a
    # real-device playlist. NOTE: DataPlayedBack does NOT fire under offline
    # manual rendering (nothing is "played back" to a device); tests that verify
    # the callback via offline render set this to DataRendered, which fires when
    # the file's data is fully rendered. See ObjC::PLAYER_COMPLETION_* constants.
    property completion_callback_type : UInt64 = ObjC::PLAYER_COMPLETION_DATA_PLAYED_BACK

    # Register a single player-level callback fired when a (non-looping) track
    # plays to its natural end. Receives the finished track's index, so the
    # consumer can advance a playlist — including while the device is locked /
    # app backgrounded (this is driven by the audio engine, not a UI timer).
    #
    # Does NOT fire for looping tracks, nor on explicit stop / pause /
    # remove_track. The native handler runs on an arbitrary audio thread; the
    # C bridge hops to the main dispatch queue before this Crystal proc is
    # invoked, so the main thread must be draining that queue (an
    # NSApplication run loop, `dispatch_main`, or `CFRunLoopRun` on the main
    # thread). A command-line program that pumps the run loop from Crystal
    # must do so on the main thread: with the default multithreaded runtime
    # the main fiber can move to another thread during a blocking call
    # (crimson-knight/crystal#118), and the callback then never arrives. Until
    # that is fixed, build such a program with `-Dwithout_mt`, or check
    # `pthread_main_np` before pumping (issue #6).
    def on_track_finished(&block : Int32 -> Nil)
      @on_track_finished = block
    end

    # Add a track. `loop: true` makes the track repeat indefinitely (e.g.
    # background music / binaural beats); one-shot tracks (affirmations) play
    # through once. Returns the track index.
    def add_track(path : String, volume : Float32 = 1.0_f32, loop : Bool = false) : Int32
      raise "Maximum #{MAX_TRACKS} tracks" if @tracks.size >= MAX_TRACKS
      raise "File not found: #{path}" unless File.exists?(path)

      node = AudioPlayerNode.new
      node.volume = volume
      file = AVAudioFile.new(path)
      format = file.processing_format

      @engine.attach(node.ptr)
      @engine.connect(node.ptr, @engine.main_mixer_node, format)

      @tracks << Track.new(path, node, file, volume, loop)
      @tracks.size - 1
    end

    def remove_track(index : Int32)
      raise IndexError.new("Invalid track index: #{index}") unless @tracks[index]?
      track = @tracks.delete_at(index)
      # Suppress the completion handler: stopping the node fires it, but this is
      # an explicit removal, not a natural end-of-file.
      @stopping = true
      track.node.stop
      ObjC.detach(@engine.ptr, track.node.ptr)
    end

    def volume(track index : Int32, level : Float32)
      raise IndexError.new("Invalid track index: #{index}") unless @tracks[index]?
      @tracks[index].node.volume = level.clamp(0.0_f32, 1.0_f32)
    end

    def master_volume=(level : Float32)
      @master_volume = level.clamp(0.0_f32, 1.0_f32)
      @mixer.output_volume = @master_volume
    end

    # ── Offline (manual) rendering — deterministic, no audio device ───────────
    # Used to machine-verify playback (e.g. that a looping track actually
    # repeats). Call BEFORE `play`, while the engine is stopped. `format` is the
    # render format (pass a track's `processing_format`); `max_frames` caps a
    # single render call.
    def enable_offline_rendering(format : LibObjC::Id, max_frames : UInt32) : Bool
      @engine.enable_manual_rendering(format, max_frames)
    end

    # The format the engine renders in after `enable_offline_rendering`.
    def manual_rendering_format : LibObjC::Id
      @engine.manual_rendering_format
    end

    # Render up to `frames` frames into `out_buffer` (status 0 = Success);
    # `out_buffer.frameLength` is set to the count produced.
    def render_offline(frames : UInt32, out_buffer : LibObjC::Id) : Int64
      @engine.render_offline(frames, out_buffer)
    end

    # ── Playback position / duration (progress bar + countdown) ───────────────

    # Duration of a track in seconds (from its audio file). 0.0 if index invalid.
    def duration_seconds(index : Int32) : Float64
      track = @tracks[index]?
      track ? track.file.duration_seconds : 0.0
    end

    # Current playback position of a track in seconds; 0.0 before playback starts
    # or if the index is invalid.
    def position_seconds(index : Int32) : Float64
      track = @tracks[index]?
      return 0.0 unless track
      samples = track.node.position_samples
      return 0.0 if samples < 0
      rate = track.file.sample_rate
      rate > 0.0 ? samples.to_f / rate : 0.0
    end

    # Start playback. Schedules files on all player nodes, starts the engine,
    # then issues a synchronized play_at_time on all nodes.
    def play
      return if @playing
      raise "No tracks added" if @tracks.empty?

      @stopping = false

      # Schedule each track. Looping tracks (music/beats) schedule a PCM buffer
      # with .loops so they repeat; one-shot tracks schedule the file once.
      # One-shot tracks register a completion handler so the consumer learns
      # when the track plays to its end (looping tracks never finish).
      @tracks.each_with_index do |track, i|
        if track.loop?
          if buffer = ObjC.pcm_buffer_for_file(track.file.ptr)
            @loop_buffers[i] = buffer
            track.node.schedule_buffer_looping(buffer)
          else
            schedule_with_completion(track, i) # fallback: play once if buffer fails
          end
        else
          schedule_with_completion(track, i)
        end
      end

      # Start the engine
      @engine.prepare unless @engine.running?
      @engine.start

      if @tracks.size == 1
        # Single track: just play immediately
        @tracks[0].node.play
      else
        # Multi-track: synchronize via play_at_time
        # Get a reference time from the first node's last render time
        # then offset slightly into the future so all nodes start together
        first_time = @tracks[0].node.last_render_time
        if first_time
          sample_rate = ObjC.audio_time_get_rate(first_time)
          sample_time = ObjC.audio_time_get_sample(first_time)
          offset_samples = (SYNC_OFFSET * sample_rate).to_i64
          future_time = ObjC.audio_time_sample(sample_time + offset_samples, sample_rate)

          @tracks.each do |track|
            track.node.play_at_time(future_time)
          end
        else
          # Fallback: play immediately if no render time available yet
          @tracks.each(&.node.play)
        end
      end

      @playing = true
    end

    # Pause all nodes (keeps engine running for quick resume).
    def pause
      return unless @playing
      # Pausing does not fire the DataPlayedBack completion (the data hasn't
      # finished playing), but set the guard defensively in case a node stops.
      @stopping = true
      @tracks.each(&.node.pause)
      @playing = false
    end

    # Resume from paused state. Re-schedules files and plays.
    def resume
      return if @playing
      return if @tracks.empty?

      @stopping = false

      # Re-schedule and play (AVAudioPlayerNode requires re-scheduling after stop/pause).
      # Re-attach completion handlers so a resumed one-shot still reports its end.
      @tracks.each_with_index do |track, i|
        if track.loop?
          track.node.schedule_file(track.file.ptr)
        else
          schedule_with_completion(track, i)
        end
        track.node.play
      end
      @playing = true
    end

    def stop
      # Explicit stop: the completion handler fires on stop too, so guard it.
      @stopping = true
      @tracks.each(&.node.stop)
      @engine.stop
      @playing = false
    end

    def track_count : Int32
      @tracks.size
    end

    # --- Lock Screen / Now Playing Integration ---

    # Set the master track whose metadata appears on lock screen.
    # Provide title/artist/duration to display. Call after play to update elapsed time.
    # artwork_path: absolute path to a lock-screen album-art image (e.g. app logo).
    def set_now_playing(title : String, artist : String = "", duration : Float64 = 0.0, artwork_path : String? = nil)
      @now_playing ||= NowPlayingInfo.new
      @now_playing_title = title
      @now_playing_artist = artist
      @now_playing_duration = duration
      @now_playing_artwork_path = artwork_path
      update_now_playing_state
    end

    # Clear lock screen now playing info.
    def clear_now_playing
      @now_playing.try(&.clear)
    end

    # Register remote command handlers (play/pause/skip from lock screen).
    # Returns the RemoteCommandCenter for further customization.
    def enable_remote_commands : RemoteCommandCenter
      rc = RemoteCommandCenter.new
      rc.on_play { play unless playing? }
      rc.on_pause { pause if playing? }
      rc.on_toggle_play_pause { playing? ? pause : (playing? ? nil : play) }
      rc.enable
      @remote_commands = rc
      rc
    end

    # Schedule a one-shot file on its node with a DataPlayedBack completion
    # handler that calls back into this player with the track index. The boxed
    # callback is rooted in @completion_boxes so the GC keeps it alive for as
    # long as the native node may invoke it.
    private def schedule_with_completion(track : Track, index : Int32)
      block = completion_block(index)
      track.node.schedule_file_with_completion(track.file.ptr, block, @completion_callback_type)
      LibBlockBridge.crystal_block_release(block)
    end

    # The native completion block for the track at `index`: when the player
    # node invokes it, the C bridge hops to the main queue and calls
    # `handle_track_finished(index)`. The caller releases it with
    # `LibBlockBridge.crystal_block_release` once the node holds its own copy.
    private def completion_block(index : Int32) : Void*
      # Capture self + index in a non-escaping Crystal proc, then box it as the
      # opaque ctx the C trampoline forwards back. (callback_type unused here —
      # we only register the DataPlayedBack type, so any fire is end-of-file.)
      player = self
      callback = ->(_callback_type : UInt64) { player.handle_track_finished(index) }
      box = Box.box(callback)
      @completion_boxes << box

      # Non-closure trampoline: everything it needs arrives via ctx.
      trampoline = LibBlockBridge::PlayerCompletionFn.new do |ctx, callback_type|
        cb = Box(Proc(UInt64, Nil)).unbox(ctx)
        cb.call(callback_type)
      end

      LibBlockBridge.crystal_player_completion_block_create(trampoline, box)
    end

    # Called (on the main queue, via the C bridge's dispatch_async) when a track
    # node's DataPlayedBack completion fires. Suppressed during explicit
    # stop/pause/remove_track so completion only signals a genuine end-of-file.
    protected def handle_track_finished(index : Int32)
      return if @stopping
      @playing = false if @tracks.size == 1
      @on_track_finished.try(&.call(index))
    end

    private def update_now_playing_state
      np = @now_playing
      return unless np
      rate = @playing ? 1.0 : 0.0
      np.update(
        title: @now_playing_title,
        artist: @now_playing_artist,
        duration: @now_playing_duration || 0.0,
        elapsed: 0.0,
        rate: rate,
        artwork_path: @now_playing_artwork_path
      )
    end

    @now_playing : NowPlayingInfo?
    @now_playing_title : String?
    @now_playing_artist : String?
    @now_playing_duration : Float64?
    @now_playing_artwork_path : String?
    @remote_commands : RemoteCommandCenter?

    @stopping : Bool
    @completion_boxes : Array(Pointer(Void))
    @on_track_finished : Proc(Int32, Nil)?
  end
end

{% end %}
