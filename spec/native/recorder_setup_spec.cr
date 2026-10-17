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
  end

  describe "Native recorder setup failure cleanup" do
    {
      {0, "ExtAudioFileCreateWithURL failed: -50", 0},
      {1, "ExtAudioFileSetProperty failed: -50", 0},
      {2, "AudioQueueNewInput failed: -50", 1},
      {3, "AudioQueueAllocateBuffer failed: -50", 1},
      {4, "AudioQueueEnqueueBuffer failed: -50", 1},
      {5, "AudioQueue start could not be scheduled", 1},
    }.each do |step, failure_message, expected_queue_disposals|
      it "releases prepared handles after #{failure_message}" do
        LibAudioSetupFixture.setup_fixture_reset(step)
        recorder = CrystalAudio::Recorder.new(output_path: "/tmp/audio-setup-fixture.wav")
        expect_raises(Exception, failure_message) { recorder.start_without_waiting }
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

      expect_raises(Exception, "AudioQueue start could not be scheduled") { recorder.start_without_waiting }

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

        expect_raises(Exception, "AudioQueue start could not be scheduled") { recorder.start_without_waiting }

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

    {0_u32, 512_u32, 1023_u32, 1025_u32, 4098_u32, UInt32::MAX}.each do |buffer_bytes|
      it "rejects unsupported buffer size #{buffer_bytes} before opening native handles" do
        LibAudioSetupFixture.setup_fixture_reset(5)

        expect_raises(ArgumentError, "mic_buffer_bytes must be frame-aligned") do
          CrystalAudio::Recorder.new(mic_buffer_bytes: buffer_bytes)
        end

        LibAudioSetupFixture.setup_fixture_file_creations.should eq(0)
        LibAudioSetupFixture.setup_fixture_buffer_allocations.should eq(0)
        LibAudioSetupFixture.setup_fixture_queue_disposals.should eq(0)
        LibAudioSetupFixture.setup_fixture_file_disposals.should eq(0)
      end
    end
  end
{% end %}
