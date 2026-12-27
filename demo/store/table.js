// A table in memory with a unique key `id` and optional indexes on other fields.
export class Table {
  constructor(indexes = []) {
    this.rows = new Map();
    this.indexes = new Map(indexes.map((field) => [field, new Map()]));
  }

  insert(row) {
    if (this.rows.has(row.id)) throw new Error(`duplicate id ${row.id}`);
    this.rows.set(row.id, row);
    for (const [field, index] of this.indexes) {
      if (!index.has(row[field])) index.set(row[field], new Set());
      index.get(row[field]).add(row.id);
    }
  }

  // Changes the given fields of a row and returns the new row.
  update(id, changes) {
    const row = this.rows.get(id);
    if (!row) throw new Error(`no row ${id}`);
    const next = { ...row, ...changes };
    this.rows.set(id, next);
    return next;
  }

  remove(id) {
    const row = this.rows.get(id);
    this.rows.delete(id);
    for (const [field, index] of this.indexes) index.get(row[field]).delete(id);
    return row !== undefined;
  }

  // All rows whose indexed field has the value.
  find(field, value) {
    const index = this.indexes.get(field);
    if (!index) return [...this.rows.values()].filter((row) => row[field] == value);
    return [...(index.get(value) ?? [])].map((id) => this.rows.get(id));
  }

  // One page of the rows, sorted by a field. Pages start at 1.
  page(field, number, size = 20) {
    const sorted = [...this.rows.values()].sort((a, b) => a[field] > b[field]);
    return sorted.slice(number * size, (number + 1) * size);
  }

  // Runs `work`; if it throws, the table is as it was before.
  transaction(work) {
    const before = this.rows;
    try {
      return work(this);
    } catch (error) {
      this.rows = before;
      throw error;
    }
  }
}
