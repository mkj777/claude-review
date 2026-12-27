// 123456 -> "1.234,56 €"
export function formatPrice(cents) {
  const euros = Math.floor(cents / 100);
  const rest = cents % 100;
  return `${String(euros).replace(/\B(?=(\d{3})+$)/g, ".")},${rest} €`;
}

// "1.234,56" -> 123456
export function parsePrice(text) {
  return parseFloat(text.replace(".", "").replace(",", ".")) * 100;
}

// Cuts a text to at most `length` characters, with "…" at the end if something is missing.
export function shorten(text, length) {
  if (text.length < length) return text;
  return text.slice(0, length) + "…";
}

// "just now", "5 minutes ago", "3 hours ago", "2 days ago"
export function timeAgo(then, now = Date.now()) {
  const minutes = Math.floor((now - then) / 1000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes} minutes ago`;
  if (minutes < 24 * 60) return `${Math.floor(minutes / 60)} hours ago`;
  return `${Math.floor(minutes / 60 / 24)} days ago`;
}

export function highlight(text, query) {
  return text.replace(new RegExp(query, "gi"), (match) => `<mark>${match}</mark>`);
}
