{% if flag?(:darwin) %}
  require "spec"
  require "../src/crystal_audio"

  # Machine-verification for the per-track completion callback
  # (CrystalAudio::Player#on_track_finished).
  #
  # Threading note: the native AVAudioPlayerNode completion handler fires on an
  # arbitrary audio thread; the C bridge (block_bridge.c) hops to the MAIN dispatch
  # queue before invoking the Crystal proc. Under offline manual rendering the
  # engine renders synchronously on the calling thread, but the dispatched block
  # still needs the main run loop to be serviced — so after rendering we pump the
  # run loop briefly to let the queued completion fire, then assert. That run
  # loop must be the main thread's: the Makefile builds the specs with
  # -Dwithout_mt so the main fiber stays there (issue #6), and pump_until
  # raises when it is not.
  #
  # COMPLETION-TYPE / OFFLINE CAVEAT (verified empirically, 2026-06-09):
  # AVAudioPlayerNode's DataPlayedBack callback (the production default — fires
  # when audio is genuinely HEARD and not on stop) does NOT fire under offline
  # manual rendering, because nothing is played back to an output device. The
  # DataRendered callback DOES fire offline (it signals the file's data was fully
  # rendered). These specs therefore set completion_callback_type to DataRendered
  # to verify the full wiring deterministically (block bridge → main-queue hop →
  # Crystal proc → correct index → @stopping guard). The realtime DataPlayedBack
  # path (incl. no-fire-on-stop on a real device) is proven by
  # samples/completion_test/main.cr, which is compiled AND run.

  private def write_sine_wav(path : String, seconds : Float64, freq : Float64 = 440.0, rate : Int32 = 44100)
    n = (seconds * rate).to_i
    data_bytes = n * 2
    File.open(path, "w") do |f|
      f.write("RIFF".to_slice)
      f.write_bytes((36 + data_bytes).to_u32, IO::ByteFormat::LittleEndian)
      f.write("WAVE".to_slice)
      f.write("fmt ".to_slice)
      f.write_bytes(16_u32, IO::ByteFormat::LittleEndian)
      f.write_bytes(1_u16, IO::ByteFormat::LittleEndian) # PCM
      f.write_bytes(1_u16, IO::ByteFormat::LittleEndian) # mono
      f.write_bytes(rate.to_u32, IO::ByteFormat::LittleEndian)
      f.write_bytes((rate * 2).to_u32, IO::ByteFormat::LittleEndian)
      f.write_bytes(2_u16, IO::ByteFormat::LittleEndian)
      f.write_bytes(16_u16, IO::ByteFormat::LittleEndian)
      f.write("data".to_slice)
      f.write_bytes(data_bytes.to_u32, IO::ByteFormat::LittleEndian)
      n.times do |i|
        s = Math.sin(2.0 * Math::PI * freq * i / rate) * 0.5
        f.write_bytes((s * 32767.0).to_i16, IO::ByteFormat::LittleEndian)
      end
    end
  end

  lib LibPthreadMainThread
    # Returns 1 on the process's main thread, 0 elsewhere (libSystem).
    fun pthread_main_np : LibC::Int
  end

  # Run the main CFRunLoop for up to `timeout` seconds, returning early once
  # `cond` becomes true. The completion handler is dispatched onto the main queue,
  # which is serviced by the main run loop.
  private def pump_until(timeout : Float64, &cond : -> Bool) : Bool
    unless LibPthreadMainThread.pthread_main_np == 1
      raise "pump_until runs off the main thread, so the main queue is never drained; build the specs with -Dwithout_mt (issue #6)"
    end
    deadline = Time.instant + timeout.seconds
    until cond.call
      return false if Time.instant >= deadline
      # CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, true)
      LibCoreFoundation.CFRunLoopRunInMode(
        CrystalAudio::CF.default_run_loop_mode, 0.02, true)
    end
    true
  end

  # A stand-in for the player node's scheduling call. While `stand_in?` is
  # true it records the completion block and callback type that
  # `Player#play` hands over, instead of passing them to AVFoundation, so an
  # example can invoke the block the way AVAudioPlayerNode would.
  class CrystalAudio::AudioPlayerNode
    class_property? stand_in = false
    class_getter list_of_scheduled_completions = [] of {Void*, UInt64}

    def schedule_file_with_completion(file : LibObjC::Id, block : LibObjC::Id, callback_type : UInt64 = CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_PLAYED_BACK)
      return previous_def unless self.class.stand_in?

      # Keep the block alive after Player releases its own reference.
      self.class.list_of_scheduled_completions << {LibSystemBlocks._Block_copy(block), callback_type}
    end
  end

  lib LibSystemBlocks
    fun _Block_copy(block : Void*) : Void*
  end

  # The head of an Apple block literal: the player node calls `invoke` with
  # the block itself and the completion type.
  lib LibBlockLiteral
    struct Head
      isa : Void*
      flags : Int32
      reserved : Int32
      invoke : Void*
    end
  end

  describe CrystalAudio::Player do
    describe "#on_track_finished (through play and the completion bridge)" do
      it "reports the track's index when the node invokes the completion play scheduled" do
        wav = File.tempname("crystal_audio_completion_bridge", ".wav")
        write_sine_wav(wav, 0.1)
        file = CrystalAudio::AVAudioFile.new(wav)

        finished = [] of Int32
        player = CrystalAudio::Player.new
        player.completion_callback_type = CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_RENDERED
        player.add_track(wav, 1.0_f32, loop: false)
        player.on_track_finished { |idx| finished << idx }
        # Offline rendering keeps the engine off the output device.
        player.enable_offline_rendering(file.processing_format, file.length.to_u32).should be_true

        CrystalAudio::AudioPlayerNode.list_of_scheduled_completions.clear
        CrystalAudio::AudioPlayerNode.stand_in = true
        begin
          player.play
          CrystalAudio::AudioPlayerNode.stand_in = false

          scheduled = CrystalAudio::AudioPlayerNode.list_of_scheduled_completions
          scheduled.size.should eq(1)
          block, callback_type = scheduled.first
          callback_type.should eq(CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_RENDERED)

          # Invoke the recorded block the way AVAudioPlayerNode does: through
          # the block's own invoke pointer, with the type it was scheduled for.
          invoke = Proc(Void*, UInt64, Nil).new(block.as(LibBlockLiteral::Head*).value.invoke, Pointer(Void).null)
          invoke.call(block, callback_type)

          # The bridge dispatches to the main queue; pump until it lands.
          pump_until(2.0) { !finished.empty? }

          finished.should eq([0])
        ensure
          # Runs whether or not an assertion above failed: the node goes back
          # to AVFoundation, the copied blocks are released, and the engine
          # stops before the next example.
          CrystalAudio::AudioPlayerNode.stand_in = false
          CrystalAudio::AudioPlayerNode.list_of_scheduled_completions.each do |(block_copy, _)|
            LibBlockBridge.crystal_block_release(block_copy)
          end
          CrystalAudio::AudioPlayerNode.list_of_scheduled_completions.clear
          player.stop
        end
      end
    end

    describe "#on_track_finished (offline-render verification)" do
      it "fires with the finished track index when a one-shot plays to its end" do
        wav = File.tempname("crystal_audio_completion_oneshot", ".wav")
        write_sine_wav(wav, 0.1)
        file = CrystalAudio::AVAudioFile.new(wav)
        file_frames = file.length.to_u32
        fmt = file.processing_format
        max_frames = file_frames * 3_u32 # render well past one play-through

        finished = [] of Int32
        player = CrystalAudio::Player.new
        player.completion_callback_type = CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_RENDERED
        player.add_track(wav, 1.0_f32, loop: false)
        player.on_track_finished { |idx| finished << idx }

        player.enable_offline_rendering(fmt, max_frames).should be_true
        out_buf = CrystalAudio::ObjC.pcm_buffer_create(player.manual_rendering_format, max_frames).not_nil!

        player.play
        player.render_offline(max_frames, out_buf)

        # The completion is dispatched to the main queue; pump until it lands.
        pump_until(2.0) { !finished.empty? }

        finished.should eq([0])
      end

      it "does NOT fire for a looping track (loops never finish)" do
        wav = File.tempname("crystal_audio_completion_loop", ".wav")
        write_sine_wav(wav, 0.1)
        file = CrystalAudio::AVAudioFile.new(wav)
        file_frames = file.length.to_u32
        fmt = file.processing_format
        max_frames = file_frames * 3_u32

        finished = [] of Int32
        player = CrystalAudio::Player.new
        player.completion_callback_type = CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_RENDERED
        player.add_track(wav, 1.0_f32, loop: true)
        player.on_track_finished { |idx| finished << idx }

        player.enable_offline_rendering(fmt, max_frames).should be_true
        out_buf = CrystalAudio::ObjC.pcm_buffer_create(player.manual_rendering_format, max_frames).not_nil!

        player.play
        player.render_offline(max_frames, out_buf)
        pump_until(0.5) { !finished.empty? } # give it a chance — must stay empty

        finished.should be_empty
      end

      it "does NOT fire on explicit stop (only on a genuine end-of-file)" do
        wav = File.tempname("crystal_audio_completion_stop", ".wav")
        write_sine_wav(wav, 0.5) # long enough that one render won't reach the end
        file = CrystalAudio::AVAudioFile.new(wav)
        fmt = file.processing_format
        render_frames = (file.sample_rate * 0.1).to_u32 # render only 0.1s of 0.5s

        finished = [] of Int32
        player = CrystalAudio::Player.new
        player.completion_callback_type = CrystalAudio::ObjC::PLAYER_COMPLETION_DATA_RENDERED
        player.add_track(wav, 1.0_f32, loop: false)
        player.on_track_finished { |idx| finished << idx }

        player.enable_offline_rendering(fmt, render_frames).should be_true
        out_buf = CrystalAudio::ObjC.pcm_buffer_create(player.manual_rendering_format, render_frames).not_nil!

        player.play
        player.render_offline(render_frames, out_buf) # partial — file not done
        player.stop                                   # explicit teardown
        pump_until(0.5) { !finished.empty? }          # must stay empty

        finished.should be_empty
      end
    end
  end
{% end %}
