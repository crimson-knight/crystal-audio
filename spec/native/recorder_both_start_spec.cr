require "spec"
require "../../src/crystal_audio"

{% if flag?(:audio_both_fixture) %}
  # This entry point links both controlled C boundaries: the AudioQueue and
  # ExtAudioFile calls of spec/fixtures/recorder_setup_fixture.c and the
  # pending system-audio tap of spec/fixtures/system_audio_pending_fixture.c.
  # The production Recorder drives a microphone-plus-system start through them.
  lib LibBothSetupFixture
    fun setup_fixture_reset(step : Int32) : Void
    fun setup_fixture_file_creations : Int32
    fun setup_fixture_file_disposals : Int32
    fun setup_fixture_queue_disposals : Int32
    fun setup_fixture_queue_stops : Int32
    fun setup_fixture_synchronous_starts : Int32
    fun setup_fixture_async_starts : Int32
  end

  lib LibBothPendingFixture
    fun pending_fixture_reset(allocation : Int32, creation : Int32) : Void
    fun pending_fixture_set_queue_status(status : Int32) : Void
    fun pending_fixture_release : Void
    fun pending_fixture_finishes : Int32
    fun pending_fixture_destroys : Int32
  end

  # Every setup step of recorder_setup_fixture.c succeeds.
  BOTH_FIXTURE_NO_SETUP_FAILURE = 5

  # {WAV files created, WAV files disposed, queue stops, queue disposals,
  # tap finishes, tap destroys}, so each example asserts them all.
  def both_fixture_counts : {Int32, Int32, Int32, Int32, Int32, Int32}
    {
      LibBothSetupFixture.setup_fixture_file_creations,
      LibBothSetupFixture.setup_fixture_file_disposals,
      LibBothSetupFixture.setup_fixture_queue_stops,
      LibBothSetupFixture.setup_fixture_queue_disposals,
      LibBothPendingFixture.pending_fixture_finishes,
      LibBothPendingFixture.pending_fixture_destroys,
    }
  end

  def both_fixture_recorder : CrystalAudio::Recorder
    CrystalAudio::Recorder.new(
      source: CrystalAudio::RecordingSource::Both,
      output_path: File.join(Dir.tempdir, "both-start-fixture-#{Process.pid}.wav")
    )
  end

  describe "Native recorder microphone-plus-system start without waiting" do
    it "starts the microphone queue and then the tap on one dispatch job, records, and stops each once" do
      LibBothSetupFixture.setup_fixture_reset(BOTH_FIXTURE_NO_SETUP_FAILURE)
      LibBothPendingFixture.pending_fixture_reset(0, 0)
      recorder = both_fixture_recorder

      recorder.start_without_waiting
      recorder.recording?.should be_true
      recorder.wait_until_microphone_started
      recorder.start_finished?.should be_false

      LibBothPendingFixture.pending_fixture_release
      recorder.start_finished?.should be_true
      recorder.wait_until_started
      recorder.recording?.should be_true
      both_fixture_counts.should eq({2, 0, 0, 0, 1, 0})

      recorder.stop
      recorder.recording?.should be_false
      both_fixture_counts.should eq({2, 2, 1, 1, 1, 1})
      # The microphone queue starts inside the tap's dispatch job, never on
      # its own dispatch start or synchronously.
      LibBothSetupFixture.setup_fixture_async_starts.should eq(0)
      LibBothSetupFixture.setup_fixture_synchronous_starts.should eq(0)

      recorder.stop
      both_fixture_counts.should eq({2, 2, 1, 1, 1, 1})
    end

    it "raises a StartError naming the microphone queue's OSStatus and disposes both files, the queue and the tap" do
      LibBothSetupFixture.setup_fixture_reset(BOTH_FIXTURE_NO_SETUP_FAILURE)
      LibBothPendingFixture.pending_fixture_reset(0, 0)
      LibBothPendingFixture.pending_fixture_set_queue_status(-66681)
      recorder = both_fixture_recorder

      recorder.start_without_waiting
      LibBothPendingFixture.pending_fixture_release
      error = expect_raises(CrystalAudio::StartError, "AudioQueueStart failed: -66681") do
        recorder.wait_until_microphone_started
      end

      error.message.should eq("AudioQueueStart failed: -66681")
      error.status.should eq(-66681)
      recorder.recording?.should be_false
      both_fixture_counts.should eq({2, 2, 0, 1, 1, 0})

      recorder.stop
      both_fixture_counts.should eq({2, 2, 0, 1, 1, 0})
    end

    it "raises a StartError naming the tap creation status and stops the started microphone" do
      LibBothSetupFixture.setup_fixture_reset(BOTH_FIXTURE_NO_SETUP_FAILURE)
      LibBothPendingFixture.pending_fixture_reset(0, 1)
      recorder = both_fixture_recorder

      recorder.start_without_waiting
      recorder.wait_until_microphone_started
      LibBothPendingFixture.pending_fixture_release
      error = expect_raises(CrystalAudio::StartError, "system_audio_tap_create failed: OSStatus 0") do
        recorder.wait_until_started
      end

      error.status.should eq(0)
      recorder.recording?.should be_false
      both_fixture_counts.should eq({2, 2, 1, 1, 1, 0})
    end
  end
{% end %}
