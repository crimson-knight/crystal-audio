#include <AudioToolbox/AudioToolbox.h>
static int failure_step, queue_disposals, file_disposals, synchronous_starts;
static int file_creations, buffer_allocations;
static unsigned int allocated_bytes, smallest_buffer, largest_buffer;
static int queue_token, file_token, buffer_token;
/* The dispatch-queue start: by default ca_audio_queue_start_async cannot be
 * scheduled (returns NULL). setup_fixture_schedule_start makes it return a
 * handle whose wait returns wait_status and whose is_finished reports
 * is_finished. */
static int is_start_schedulable, scheduled_wait_status, scheduled_is_finished;
static int async_starts, start_waits, queue_stops, pending_token;
void setup_fixture_reset(int step) {
  failure_step = step; queue_disposals = 0; file_disposals = 0; synchronous_starts = 0;
  file_creations = 0; buffer_allocations = 0; allocated_bytes = 0;
  smallest_buffer = 0; largest_buffer = 0;
  is_start_schedulable = 0; scheduled_wait_status = 0; scheduled_is_finished = 1;
  async_starts = 0; start_waits = 0; queue_stops = 0;
}
void setup_fixture_schedule_start(int wait_status, int is_finished) {
  is_start_schedulable = 1; scheduled_wait_status = wait_status; scheduled_is_finished = is_finished;
}
int setup_fixture_async_starts(void) { return async_starts; }
int setup_fixture_start_waits(void) { return start_waits; }
int setup_fixture_queue_stops(void) { return queue_stops; }
int setup_fixture_queue_disposals(void) { return queue_disposals; }
int setup_fixture_file_disposals(void) { return file_disposals; }
int setup_fixture_synchronous_starts(void) { return synchronous_starts; }
int setup_fixture_file_creations(void) { return file_creations; }
int setup_fixture_buffer_allocations(void) { return buffer_allocations; }
unsigned int setup_fixture_allocated_bytes(void) { return allocated_bytes; }
unsigned int setup_fixture_smallest_buffer(void) { return smallest_buffer; }
unsigned int setup_fixture_largest_buffer(void) { return largest_buffer; }
OSStatus ExtAudioFileCreateWithURL(CFURLRef url, AudioFileTypeID type,
                                 const AudioStreamBasicDescription *format,
                                 const AudioChannelLayout *layout, UInt32 flags,
                                 ExtAudioFileRef *file) {
  (void)url; (void)type; (void)format; (void)layout; (void)flags;
  ++file_creations;
  *file = (ExtAudioFileRef)&file_token; return failure_step == 0 ? -50 : 0;
}
OSStatus ExtAudioFileSetProperty(ExtAudioFileRef file, ExtAudioFilePropertyID property,
                                UInt32 size, const void *value) {
  (void)file; (void)property; (void)size; (void)value; return failure_step == 1 ? -50 : 0;
}
OSStatus ExtAudioFileDispose(ExtAudioFileRef file) { (void)file; ++file_disposals; return 0; }
OSStatus AudioQueueNewInput(const AudioStreamBasicDescription *format, AudioQueueInputCallback callback,
                           void *context, CFRunLoopRef runloop, CFStringRef mode, UInt32 flags,
                           AudioQueueRef *queue) {
  (void)format; (void)callback; (void)context; (void)runloop; (void)mode; (void)flags;
  *queue = (AudioQueueRef)&queue_token; return failure_step == 2 ? -50 : 0;
}
OSStatus AudioQueueAllocateBuffer(AudioQueueRef queue, UInt32 size, AudioQueueBufferRef *buffer) {
  (void)queue;
  ++buffer_allocations;
  allocated_bytes += size;
  if (smallest_buffer == 0 || size < smallest_buffer) smallest_buffer = size;
  if (size > largest_buffer) largest_buffer = size;
  *buffer = (AudioQueueBufferRef)&buffer_token; return failure_step == 3 ? -50 : 0;
}
OSStatus AudioQueueEnqueueBuffer(AudioQueueRef queue, AudioQueueBufferRef buffer, UInt32 packets,
                               const AudioStreamPacketDescription *descriptions) {
  (void)queue; (void)buffer; (void)packets; (void)descriptions; return failure_step == 4 ? -50 : 0;
}
OSStatus AudioQueueStart(AudioQueueRef queue, const AudioTimeStamp *timestamp) {
  (void)queue; (void)timestamp; ++synchronous_starts; return 0;
}
OSStatus AudioQueueStop(AudioQueueRef queue, Boolean immediate) { (void)queue; (void)immediate; ++queue_stops; return 0; }
OSStatus AudioQueueDispose(AudioQueueRef queue, Boolean immediate) { (void)queue; (void)immediate; ++queue_disposals; return 0; }
void *ca_audio_queue_start_async(void *queue) {
  (void)queue;
  if (!is_start_schedulable) return 0;
  ++async_starts; return &pending_token;
}
int ca_audio_queue_start_wait(void *pending) {
  if (pending != &pending_token) return -1;
  ++start_waits; return scheduled_wait_status;
}
int ca_audio_queue_start_is_finished(void *pending) { (void)pending; return scheduled_is_finished; }
void ca_audio_input_warm_up_async(const unsigned char *device) { (void)device; }
