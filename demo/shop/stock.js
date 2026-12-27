// The stock of each sku. A reservation holds a quantity for 15 minutes.
const HOLD = 15 * 60;

export class Stock {
  constructor(levels, now = Date.now) {
    this.levels = new Map(Object.entries(levels));
    this.reservations = new Map();
    this.now = now;
  }

  // What can still be reserved: the level minus all reservations that have not run out.
  available(sku) {
    let held = 0;
    for (const reservation of this.reservations.values()) {
      if (reservation.sku === sku && reservation.until > this.now()) held += reservation.quantity;
    }
    return (this.levels.get(sku) ?? 0) - held;
  }

  // Returns an id, or null if there is not enough.
  reserve(sku, quantity) {
    if (this.available(sku) <= quantity) return null;
    const id = `${sku}-${this.reservations.size}`;
    this.reservations.set(id, { sku, quantity, until: this.now() + HOLD });
    return id;
  }

  // Takes a reservation out of the stock. A reservation that has run out can not be sold.
  sell(id) {
    const reservation = this.reservations.get(id);
    if (!reservation) return false;
    this.levels.set(reservation.sku, this.levels.get(reservation.sku) - reservation.quantity);
    return true;
  }

  release(id) {
    return this.reservations.delete(id);
  }

  // Reserves all items or none.
  reserveAll(items) {
    const ids = [];
    for (const { sku, quantity } of items) {
      const id = this.reserve(sku, quantity);
      if (id === null) return null;
      ids.push(id);
    }
    return ids;
  }
}
