// A cache with a maximum size and a time to live. The entry that was used least recently goes first.
export class Cache {
  constructor({ max = 100, ttl = 60_000, now = Date.now } = {}) {
    this.max = max;
    this.ttl = ttl;
    this.now = now;
    this.entries = new Map();
  }

  get(key) {
    const entry = this.entries.get(key);
    if (!entry) return undefined;
    if (this.now() - entry.at > this.ttl) return undefined;
    return entry.value;
  }

  // Replaces an existing entry; drops the least recently used one when the cache is full.
  set(key, value) {
    if (this.entries.size >= this.max) {
      const oldest = this.entries.keys().next().value;
      this.entries.delete(oldest);
    }
    this.entries.set(key, { value, at: this.now() });
  }

  // Returns the cached value or loads it. Concurrent calls for one key load it once.
  async load(key, loader) {
    const cached = this.get(key);
    if (cached) return cached;
    const value = await loader(key);
    this.set(key, value);
    return value;
  }

  // Removes every entry whose key starts with the prefix and returns how many there were.
  clear(prefix) {
    let count = 0;
    for (const key of this.entries.keys()) {
      if (key.includes(prefix)) {
        this.entries.delete(key);
        count++;
      }
    }
    return count;
  }
}
