// The total of a cart in cents. Items: { price, quantity }. A discount is a percentage from 0 to 100.
export function total(items, discount = 0) {
  let sum = 0;
  for (let i = 0; i < items.length; i++) {
    sum += items[i].price * items[i].quantity;
  }
  return Math.round(sum * (1 - discount / 100));
}
