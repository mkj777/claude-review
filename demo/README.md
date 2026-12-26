# Demo shop

A small shop in plain Node, without dependencies. Amounts are integers in cents. Times are milliseconds since 1970 in UTC.

- `store/` keeps the data: a cache, a journal on disk, a table with an index.
- `shop/` holds the rules: cart, discounts, stock, invoices.
- `server/` answers HTTP requests: sessions, routes, uploads.
- `client/` talks to the server: retries, paging, formatting.

Rules: a function never changes its arguments. Every route except `/login` and `/health` needs a session.
