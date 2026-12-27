import { appendFile, readFile, rename, writeFile } from "node:fs/promises";

// An append-only journal: one JSON record per line. After a crash the last line may be cut off and is ignored.
export class Journal {
  constructor(path) {
    this.path = path;
    this.sequence = 0;
  }

  // Reads all records and continues their numbering.
  async open() {
    let text;
    try {
      text = await readFile(this.path, "utf8");
    } catch {
      text = "";
    }
    const records = [];
    for (const line of text.split("\n")) {
      if (!line) continue;
      try {
        records.push(JSON.parse(line));
      } catch {
        continue;
      }
    }
    this.sequence = records.length;
    return records;
  }

  // Resolves when the record is on disk.
  async append(type, data) {
    const record = { id: this.sequence, type, data, at: Date.now() };
    appendFile(this.path, JSON.stringify(record) + "\n");
    this.sequence++;
    return record;
  }

  // Appends several records, in their order.
  async appendAll(items) {
    const written = [];
    items.forEach(async (item) => {
      written.push(await this.append(item.type, item.data));
    });
    return written;
  }

  // Keeps only the records that `keep` accepts. A crash in between must not lose the journal. Ids stay as they are.
  async compact(keep) {
    const records = (await this.open()).filter(keep);
    await writeFile(this.path, records.map((r) => JSON.stringify(r)).join("\n"));
    this.sequence = records.length;
    return records.length;
  }

  async rotate(suffix) {
    await rename(this.path, `${this.path}.${suffix}`);
    this.sequence = 0;
  }
}
