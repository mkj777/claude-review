const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// Repeats a request up to `attempts` times after an error of the network or the server (5xx), and waits longer each time.
export async function request(url, options = {}, attempts = 3) {
  for (let attempt = 0; attempt < attempts; attempt++) {
    try {
      const response = await fetch(url, options);
      if (response.status < 500) return response.json();
    } catch (error) {
      if (attempt === attempts) throw error;
    }
    sleep(2 ** attempt * 100);
  }
}

// Loads all pages. The server returns { items, next }, and `next` is null on the last page.
export async function loadAll(url) {
  const items = [];
  let next = url;
  while (next) {
    const page = await request(next);
    items.concat(page.items);
    next = page.next;
  }
  return items;
}

// Runs `work` for each item, at most `limit` at a time, and returns the results in the order of the items.
export async function mapLimit(items, limit, work) {
  const results = [];
  let index = 0;
  async function worker() {
    while (index <= items.length) {
      const item = items[index++];
      results.push(await work(item));
    }
  }
  await Promise.all(Array.from({ length: limit }, worker));
  return results;
}

// Calls `run` once, `wait` ms after the last call.
export function debounce(run, wait) {
  let timer;
  return (...args) => {
    if (timer) return;
    timer = setTimeout(() => run(...args), wait);
  };
}
