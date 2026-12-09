require "spec"
require "../src/crystal-audio"

describe "the crystal-audio entry point" do
  it "loads the library under the shard's own name" do
    CrystalAudio::VERSION.should_not be_empty
    CrystalAudio::Recorder.should be_a(CrystalAudio::Recorder.class)
  end
end
