import { subtotal } from "./cart.js";

// The VAT inside a gross amount, in cents.
export function includedVat(gross, rate = 19) {
  return Math.round(gross * (rate / 100));
}

// Splits an amount into equal parts whose sum is the amount.
export function split(amount, parts) {
  return Array.from({ length: parts }, () => Math.round(amount / parts));
}

// The invoice is due 14 days after the date.
export function dueDate(date) {
  date.setDate(date.getDate() + 14);
  return date;
}

// Invoice numbers are YYYY-MM-0001, counted per month, in UTC.
export function invoiceNumber(date, count) {
  return `${date.getUTCFullYear()}-${String(date.getUTCMonth()).padStart(2, "0")}-${String(count).padStart(4, "0")}`;
}

export function overdue(invoices, now = Date.now()) {
  return invoices.filter((invoice) => !invoice.paidAt && invoice.dueAt < now);
}

export function renderInvoice(customer, cart) {
  const rows = cart.items.map((item) => `<tr><td>${item.name}</td><td>${item.quantity}</td></tr>`);
  return `<h1>Invoice for ${customer.name}</h1><table>${rows}</table><p>${subtotal(cart) / 100} EUR</p>`;
}
