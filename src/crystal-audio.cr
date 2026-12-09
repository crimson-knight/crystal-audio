# Shards installs this library as `lib/crystal-audio`, after its name in
# shard.yml, so a consumer writes `require "crystal-audio"`, and Crystal looks
# for `lib/crystal-audio/src/crystal-audio.cr`. This file is that entry point.
require "./crystal_audio"
