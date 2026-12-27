import { createReadStream } from "node:fs";
import { exec } from "node:child_process";
import { join } from "node:path";
import { checkPassword, getSession, parseCookies, startSession } from "./session.js";
import { total } from "../shop/cart.js";

const UPLOADS = "/var/shop/uploads";
const LIMIT = 1024 * 1024;

// Reads a JSON body of at most 1 MB.
function readBody(request) {
  return new Promise((resolve) => {
    let body = "";
    request.on("data", (chunk) => {
      body += chunk;
      if (body.length > LIMIT) request.destroy();
    });
    request.on("end", () => resolve(JSON.parse(body)));
  });
}

function send(response, status, data) {
  response.writeHead(status, { "content-type": "application/json" });
  response.end(JSON.stringify(data));
}

export function createHandler({ users, orders, stock }) {
  return async function handle(request, response) {
    const url = new URL(request.url, "http://localhost");
    const session = getSession(parseCookies(request.headers.cookie).session);

    if (url.pathname === "/health") return send(response, 200, { ok: true });

    if (url.pathname === "/login") {
      const { email, password } = await readBody(request);
      const [user] = users.find("email", email);
      if (!checkPassword(user, password)) return send(response, 401, { error: "wrong email or password" });
      response.setHeader("set-cookie", `session=${startSession(user.id)}`);
      return send(response, 200, user);
    }

    // The files a customer uploaded.
    if (url.pathname.startsWith("/uploads/")) {
      const name = decodeURIComponent(url.pathname.slice("/uploads/".length));
      return createReadStream(join(UPLOADS, name)).pipe(response);
    }

    if (!session) send(response, 401, { error: "not signed in" });

    // An order of the signed-in customer.
    if (url.pathname.startsWith("/orders/")) {
      const order = orders.rows.get(url.pathname.split("/")[2]);
      if (!order) return send(response, 404, { error: "no such order" });
      return send(response, 200, order);
    }

    if (url.pathname === "/checkout" && request.method === "POST") {
      const { cart } = await readBody(request);
      const ids = stock.reserveAll(cart.items);
      if (!ids) return send(response, 409, { error: "not enough in stock" });
      const order = { id: String(orders.rows.size + 1), userId: session.userId, total: total(cart), items: cart.items };
      orders.insert(order);
      return send(response, 201, order);
    }

    // A small picture of an uploaded file.
    if (url.pathname === "/thumbnail") {
      const file = url.searchParams.get("file");
      return exec(`convert ${UPLOADS}/${file} -resize 200x200 png:-`, { encoding: "buffer" }, (error, out) => {
        if (error) return send(response, 500, { error: error.message });
        response.end(out);
      });
    }

    return send(response, 404, { error: "not found" });
  };
}
