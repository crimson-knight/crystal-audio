require "spec"
require "../../src/crystal_audio"

{% if flag?(:audio_setup_fixture) %}
  lib LibAudioSetupFixture
    fun setup_fixture_reset(step : Int32) : Void
    fun setup_fixture_queue_disposals : Int32
    fun setup_fixture_file_disposals : Int32
    fun setup_fixture_synchronous_starts : Int32
    fun setup_fixture_file_creations : Int32
    fun setup_fixture_buffer_allocations : Int32
    fun setup_fixture_allocated_bytes : UInt32
    fun setup_fixture_smallest_buffer : UInt32
    fun setup_fixture_largest_buffer : UInt32
    fun setup_fixture_schedule_start(wait_status : Int32, is_finished : Int32) : Void
    fun setup_fixture_async_starts : Int32
    fun setup_fixture_start_waits : Int32
    fun setup_fixture_queue_stops : Int32
  end

  # Every setup step succeeds; only the dispatch-queue start stays as the
  # spec configures it.
  SETUP_FIXTURE_NO_SETUP_FAILURE = 5

  # The native start counters, in one tuple so each example asserts them all:
  # {dispatch-queue starts, waits on them, synchronous starts, queue stops,
  # queue disposals, WAV file disposals}.
  def setup_fixture_start_counts : {Int32, Int32, Int32, Int32, Int32, Int32}
    {
      LibAudioSetupFixture.setup_fixture_async_starts,
      LibAudioSetupFixture.setup_fixture_start_waits,
      LibAudioSetupFixture.setup_fixture_synchronous_starts,
      LibAudioSetupFixture.setup_fixture_queue_stops,
      LibAudioSetupFixture.setup_fixture_queue_disposals,
      LibAudioSetupFixture.setup_fixture_file_disposals,
    }
  end

  describe "Native recorder setup failure cleanup" do
    {
      {0, "ExtAudioFileCreateWithURL failed: -50", 0, -50},
      {1, "ExtAudioFileSetProperty failed: -50", 0, -50},
      {2, "AudioQueueNewInput failed: -50", 1, -50},
      {3, "AudioQueueAllocateBuffer failed: -50", 1, -50},
      {4, "AudioQueueEnqueueBuffer failed: -50", 1, -50},
      {5, "AudioQueue start could not be scheduled", 1, nil},
    }.each do |step, failure_message, expected_queue_disposals, expected_status|
      it "releases prepared handles after #{failure_message}" do
        LibAudioSetupFixture.setup_fixture_reset(step)
        recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-setup-fixture.wav")
        error = expect_raises(CrystalAudio::StartError, failure_message) { recorder.start_without_waiting }
        error.message.should eq(failure_message)
        error.status.should eq(expected_status)
        recorder.recording?.should be_false
        LibAudioSetupFixture.setup_fixture_file_disposals.should eq(1)
        LibAudioSetupFixture.setup_fixture_queue_disposals.should eq(expected_queue_disposals)
        LibAudioSetupFixture.setup_fixture_synchronous_starts.should eq(0)
      ensure
        recorder.try(&.stop)
      end
    end
  end

  describe "Native recorder microphone buffer capacity" do
    it "keeps the existing three 4096-byte buffers for default callers" do
      LibAudioSetupFixture.setup_fixture_reset(5)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-buffer-default-fixture.wav")

      expect_raises(CrystalAudio::StartError, "AudioQueue start could not be scheduled") { recorder.start_without_waiting }

      LibAudioSetupFixture.setup_fixture_buffer_allocations.should eq(3)
      LibAudioSetupFixture.setup_fixture_allocated_bytes.should eq(12_288_u32)
      LibAudioSetupFixture.setup_fixture_smallest_buffer.should eq(4096_u32)
      LibAudioSetupFixture.setup_fixture_largest_buffer.should eq(4096_u32)
      LibAudioSetupFixture.setup_fixture_queue_disposals.should eq(1)
      LibAudioSetupFixture.setup_fixture_file_disposals.should eq(1)
    ensure
      recorder.try(&.stop)
    end

    {
      {1024_u32, 12, 12_288_u32},
      {2560_u32, 5, 12_800_u32},
      {4096_u32, 3, 12_288_u32},
    }.each do |buffer_bytes, buffer_count, queued_bytes|
      it "allocates #{buffer_count} buffers of #{buffer_bytes} bytes while preserving queued headroom" do
        LibAudioSetupFixture.setup_fixture_reset(5)
        recorder = CrystalAudio::Recorder.new(
          output_path: "/tmp/audio-buffer-capacity-fixture.wav",
          mic_buffer_bytes: buffer_bytes
        )

        expect_raises(CrystalAudio::StartError, "AudioQueue start could not be scheduled") { recorder.start_without_waiting }

        LibAudioSetupFixture.setup_fixture_buffer_allocations.should eq(buffer_count)
        LibAudioSetupFixture.setup_fixture_allocated_bytes.should eq(queued_bytes)
        LibAudioSetupFixture.setup_fixture_allocated_bytes.should be >= 12_288_u32
        LibAudioSetupFixture.setup_fixture_smallest_buffer.should eq(buffer_bytes)
        LibAudioSetupFixture.setup_fixture_largest_buffer.should eq(buffer_bytes)
        LibAudioSetupFixture.setup_fixture_queue_disposals.should eq(1)
        LibAudioSetupFixture.setup_fixture_file_disposals.should eq(1)
      ensure
        recorder.try(&.stop)
      end
    end

    # The edges: 1024 and 4096 are accepted above. One step outside each
    # edge is refused by the range check alone (1022 and 4098 are
    # frame-aligned), the alignment check is refused alone inside the range
    # (1025, 4095), and the values that would break the buffer arithmetic
    # (0 divides by zero, UInt32::MAX overflows) are refused first.
    {
      {1022_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 1022"},
      {1023_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 1023"},
      {4097_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 4097"},
      {4098_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 4098"},
      {1025_u32, "mic_buffer_bytes must be a multiple of the 2-byte frame, got 1025"},
      {4095_u32, "mic_buffer_bytes must be a multiple of the 2-byte frame, got 4095"},
      {0_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 0"},
      {512_u32, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 512"},
      {UInt32::MAX, "mic_buffer_bytes must be between 1024 and 4096 bytes, got 4294967295"},
    }.each do |buffer_bytes, refusal_message|
      it "rejects buffer size #{buffer_bytes} before opening native handles, naming the value and the rule" do
        LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)

        error = expect_raises(ArgumentError, refusal_message) do
          CrystalAudio::Recorder.new(mic_buffer_bytes: buffer_bytes)
        end

        error.message.should eq(refusal_message)
        LibAudioSetupFixture.setup_fixture_file_creations.should eq(0)
        LibAudioSetupFixture.setup_fixture_buffer_allocations.should eq(0)
        LibAudioSetupFixture.setup_fixture_queue_disposals.should eq(0)
        LibAudioSetupFixture.setup_fixture_file_disposals.should eq(0)
      end
    end
  end

  describe "Native recorder microphone start without waiting" do
    it "starts the queue on the dispatch queue, confirms it, records, and stops with each handle released once" do
      LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)
      LibAudioSetupFixture.setup_fixture_schedule_start(0, 1)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-start-success-fixture.wav")

      recorder.start_without_waiting
      recorder.recording?.should be_true
      setup_fixture_start_counts.should eq({1, 0, 0, 0, 0, 0})

      recorder.start_finished?.should be_true
      recorder.wait_until_started
      recorder.recording?.should be_true
      setup_fixture_start_counts.should eq({1, 1, 0, 0, 0, 0})

      recorder.stop
      recorder.recording?.should be_false
      setup_fixture_start_counts.should eq({1, 1, 0, 1, 1, 1})

      recorder.stop
      setup_fixture_start_counts.should eq({1, 1, 0, 1, 1, 1})
    end

    it "reports an unfinished start until it is confirmed, then reports finished" do
      LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)
      LibAudioSetupFixture.setup_fixture_schedule_start(0, 0)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-start-unfinished-fixture.wav")

      recorder.start_without_waiting
      recorder.start_finished?.should be_false
      recorder.wait_until_microphone_started
      recorder.start_finished?.should be_true
      recorder.recording?.should be_true
      recorder.stop

      setup_fixture_start_counts.should eq({1, 1, 0, 1, 1, 1})
    end

    it "confirms a pending start inside stop when nobody waited for it" do
      LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)
      LibAudioSetupFixture.setup_fixture_schedule_start(0, 1)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-start-unconfirmed-fixture.wav")

      recorder.start_without_waiting
      recorder.stop

      recorder.recording?.should be_false
      setup_fixture_start_counts.should eq({1, 1, 0, 1, 1, 1})
    end

    it "raises a StartError naming a failed start's OSStatus and disposes everything" do
      LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)
      LibAudioSetupFixture.setup_fixture_schedule_start(-66681, 1)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-start-failure-fixture.wav")

      recorder.start_without_waiting
      error = expect_raises(CrystalAudio::StartError, "AudioQueueStart failed: -66681") do
        recorder.wait_until_started
      end

      error.message.should eq("AudioQueueStart failed: -66681")
      error.status.should eq(-66681)
      recorder.recording?.should be_false
      setup_fixture_start_counts.should eq({1, 1, 0, 0, 1, 1})

      recorder.stop
      setup_fixture_start_counts.should eq({1, 1, 0, 0, 1, 1})
    end

    it "raises a failed pending start's StartError from stop and disposes everything once" do
      LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)
      LibAudioSetupFixture.setup_fixture_schedule_start(-50, 1)
      recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-start-stop-failure-fixture.wav")

      recorder.start_without_waiting
      error = expect_raises(CrystalAudio::StartError, "AudioQueueStart failed: -50") { recorder.stop }

      error.status.should eq(-50)
      recorder.recording?.should be_false
      setup_fixture_start_counts.should eq({1, 1, 0, 0, 1, 1})
    end
  end

  describe "Native recorder input device UID" do
    context "no length limit: any non-empty UID without a NUL byte is accepted" do
      {"a", "u" * 4096}.each do |input_device_uid|
        it "accepts a #{input_device_uid.size}-character UID without opening native handles" do
          LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)

          recorder = CrystalAudio::Recorder.new(input_device_uid: input_device_uid)
          CrystalAudio::Recorder.warm_up_input(input_device_uid)

          recorder.input_device_uid.should eq(input_device_uid)
          LibAudioSetupFixture.setup_fixture_file_creations.should eq(0)
        end
      end
    end

    {
      {"", "input_device_uid must not be empty"},
      {"Built\0In", %(input_device_uid must not contain a NUL byte, got "Built\\u0000In")},
      {"\0", %(input_device_uid must not contain a NUL byte, got "\\u0000")},
    }.each do |input_device_uid, refusal_message|
      it "refuses UID #{input_device_uid.inspect} when the recorder is created and when warming up" do
        LibAudioSetupFixture.setup_fixture_reset(SETUP_FIXTURE_NO_SETUP_FAILURE)

        error = expect_raises(ArgumentError, refusal_message) do
          CrystalAudio::Recorder.new(input_device_uid: input_device_uid)
        end
        error.message.should eq(refusal_message)

        warm_up_error = expect_raises(ArgumentError, refusal_message) do
          CrystalAudio::Recorder.warm_up_input(input_device_uid)
        end
        warm_up_error.message.should eq(refusal_message)
        LibAudioSetupFixture.setup_fixture_file_creations.should eq(0)
      end
    end
  end
{% end %}
