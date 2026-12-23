import type { D1Database } from '@cloudflare/workers-types';
import { ApiError } from './api.ts';

/** The phone's extras while the diary lives on Trakt alone (see `phoneExtras` in the schema): the
 * app reads the newest copy, merges it with its own (newer change wins) and saves the result.
 * One row; the body is the app's JSON, kept as text and never interpreted here. */
const ROW = 'owner';
/** In UTF-8 bytes, with room for the row's other columns: D1 keeps at most 2,000,000 bytes in one
 * string or row, so the 4 MB this allowed (counted in JavaScript characters) could pass here and then
 * fail to store, and the extras stopped syncing. */
export const PHONE_EXTRAS_LIMIT = 1_900_000;

/** The table, made the first time it's used in this isolate (the same as migration 0027, which
 * is safe to apply after it): the endpoint needs no separate migration step to start working. */
let ensured = false;
async function ensureTable(db: D1Database): Promise<void> {
  if (ensured) return;
  await db
    .prepare(
      'CREATE TABLE IF NOT EXISTS phone_extras (id text PRIMARY KEY NOT NULL, body text NOT NULL, updated_at text NOT NULL)'
    )
    .run();
  ensured = true;
}

export async function readPhoneExtras(
  db: D1Database
): Promise<{ body: string | null; updatedAt: string | null }> {
  await ensureTable(db);
  const row = await db
    .prepare('SELECT body, updated_at AS updatedAt FROM phone_extras WHERE id = ?')
    .bind(ROW)
    .first<{ body: string; updatedAt: string }>();
  return { body: row?.body ?? null, updatedAt: row?.updatedAt ?? null };
}

export async function savePhoneExtras(
  db: D1Database,
  input: unknown,
  now = new Date()
): Promise<{ updatedAt: string }> {
  const body =
    typeof (input as { body?: unknown } | null)?.body === 'string'
      ? (input as { body: string }).body
      : '';
  if (!body) throw new ApiError(400, 'invalid_input', 'Send the extras as JSON text.');
  if (new TextEncoder().encode(body).byteLength > PHONE_EXTRAS_LIMIT)
    throw new ApiError(
      413,
      'too_large',
      'Extras exceed 1.9 MB. Reduce synced folders or notes and retry.'
    );
  try {
    const parsed: unknown = JSON.parse(body);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed))
      throw new Error('not an object');
  } catch {
    throw new ApiError(400, 'invalid_input', 'The extras are not a JSON object.');
  }
  const base = (input as { expectedUpdatedAt?: unknown }).expectedUpdatedAt;
  if (base !== null && (typeof base !== 'string' || !Number.isFinite(Date.parse(base))))
    throw new ApiError(
      409,
      'stale_copy',
      'Update the app and read the current extras before saving.'
    );
  // Concurrent writes, even in the same millisecond, must never share a revision.
  const updatedAt = new Date(
    Math.max(now.getTime(), base === null ? 0 : Date.parse(base) + 1)
  ).toISOString();
  await ensureTable(db);
  const statement =
    base === null
      ? db
          .prepare(
            'INSERT INTO phone_extras (id, body, updated_at) VALUES (?, ?, ?) ON CONFLICT(id) DO NOTHING RETURNING updated_at'
          )
          .bind(ROW, body, updatedAt)
      : db
          .prepare(
            'UPDATE phone_extras SET body = ?, updated_at = ? WHERE id = ? AND updated_at = ? RETURNING updated_at'
          )
          .bind(body, updatedAt, ROW, base);
  if (!(await statement.first()))
    throw new ApiError(409, 'stale_copy', 'Extras changed on another device. Refresh and retry.');
  return { updatedAt };
}
