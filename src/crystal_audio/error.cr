module CrystalAudio
  # The base class of the errors crystal-audio raises for its own failures,
  # so a caller can rescue every one of them with a single clause.
  class Error < Exception
  end

  # Raised when a recording or a system-audio capture could not start: a
  # native call failed while it prepared or started the recording, or the
  # start could not be scheduled on a dispatch queue. Everything the start
  # had opened is disposed before this is raised.
  #
  # ```
  # begin
  #   recorder.wait_until_started
  # rescue ex : CrystalAudio::StartError
  #   ex.status # => -50, the OSStatus of the call that failed
  # end
  # ```
  class StartError < Error
    # The OSStatus the failing native call returned, or `nil` when no native
    # call returned one (the start could not be scheduled).
    getter status : Int32?

    def initialize(message : String, @status : Int32? = nil)
      super(message)
    end
  end

  # Identifies an input device selection failure while configuring an AudioQueue.
  class InputDeviceSelectionError < Error
    # The UID that AudioQueue could not select.
    getter input_device_uid : String

    # The OSStatus returned while AudioQueue selected the input device.
    getter status : Int32

    def initialize(@input_device_uid : String, @status : Int32)
      super("AudioQueueSetProperty(kAudioQueueProperty_CurrentDevice) failed for input device UID '#{@input_device_uid}': OSStatus #{@status}")
    end
  end
end
