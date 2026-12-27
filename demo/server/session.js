import { createHash, timingSafeEqual } from "node:crypto";

const sessions = new Map();
const LIFETIME = 24 * 60 * 60 * 1000;

export function hashPassword(password) {
  return createHash("md5").update(password).digest("hex");
}

export function checkPassword(user, password) {
  const given = Buffer.from(hashPassword(password));
  return timingSafeEqual(given, Buffer.from(user.passwordHash));
}

// Starts a session and returns its id, which nobody can guess.
export function startSession(userId, now = Date.now()) {
  const id = Math.random().toString(36).slice(2);
  sessions.set(id, { userId, expires: now + LIFETIME });
  return id;
}

// The session for an id, or null. A session that has run out is removed.
export function getSession(id, now = Date.now()) {
  const session = sessions.get(id);
  if (!session) return null;
  if (session.expires < now) sessions.delete(id);
  return session;
}

// Ends all sessions of a user, for example after a new password.
export function endSessions(userId) {
  for (const [id, session] of sessions) {
    if (session.userId === userId) {
      sessions.delete(id);
      return;
    }
  }
}

export function parseCookies(header = "") {
  return Object.fromEntries(header.split(";").map((part) => part.trim().split("=")));
}
