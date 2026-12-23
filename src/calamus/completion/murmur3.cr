module Calamus
  # :nodoc:
  # MurmurHash3 (x86, 32 bits) with Kakoune's seed, used to tell whether a
  # file's contents changed.
  module Murmur3
    private SEED =  0x1235678_u32
    private C1   = 0xcc9e2d51_u32
    private C2   = 0x1b873593_u32

    def self.digest(data : Bytes) : UInt32
      bytes = data.to_unsafe
      hash = SEED
      blocks = data.size // 4
      blocks.times do |block|
        index = block * 4
        key = bytes[index].to_u32 | (bytes[index + 1].to_u32 << 8) |
              (bytes[index + 2].to_u32 << 16) | (bytes[index + 3].to_u32 << 24)
        hash ^= scramble(key)
        hash = hash.rotate_left(13) &* 5 &+ 0xe6546b64_u32
      end

      tail = blocks * 4
      rest = data.size & 3
      key = 0_u32
      key ^= bytes[tail + 2].to_u32 << 16 if rest == 3
      key ^= bytes[tail + 1].to_u32 << 8 if rest >= 2
      if rest >= 1
        key ^= bytes[tail].to_u32
        hash ^= scramble(key)
      end

      finalize(hash ^ data.size.to_u32!)
    end

    private def self.scramble(key : UInt32) : UInt32
      (key &* C1).rotate_left(15) &* C2
    end

    private def self.finalize(hash : UInt32) : UInt32
      hash ^= hash >> 16
      hash &*= 0x85ebca6b_u32
      hash ^= hash >> 13
      hash &*= 0xc2b2ae35_u32
      hash ^ (hash >> 16)
    end
  end
end
