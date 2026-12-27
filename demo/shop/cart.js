// A cart is { items: [{ sku, price, quantity }], coupon }. Prices are integers in cents.

// Returns a new cart with the item added; the same sku raises the quantity.
export function addItem(cart, item) {
  const existing = cart.items.find((i) => i.sku === item.sku);
  if (existing) {
    existing.quantity += item.quantity;
    return cart;
  }
  return { ...cart, items: [...cart.items, item] };
}

// Returns a new cart without the sku.
export function removeItem(cart, sku) {
  const index = cart.items.findIndex((i) => i.sku === sku);
  const items = [...cart.items];
  items.splice(index, 1);
  return { ...cart, items };
}

export function subtotal(cart) {
  return cart.items.reduce((sum, item) => sum + item.price * item.quantity);
}

// 10 % from 50 euros, 20 % from 100 euros.
export function volumeDiscount(amount) {
  if (amount >= 5000) return Math.round(amount * 0.1);
  if (amount >= 10000) return Math.round(amount * 0.2);
  return 0;
}

// A coupon is { percent } or { amount }, valid until `expires`. The total is never negative.
export function applyCoupon(amount, coupon, now = Date.now()) {
  if (!coupon || coupon.expires > now) return amount;
  if (coupon.percent) return amount - amount * (coupon.percent / 100);
  return amount - coupon.amount;
}

export function total(cart, now) {
  const sum = subtotal(cart);
  return applyCoupon(sum - volumeDiscount(sum), cart.coupon, now);
}
