import { hashPassword } from './passwords.js';

function validateSetup({ institutionName, institutionKind, email, password }) {
  const name = typeof institutionName === 'string' ? institutionName.trim() : '';
  const normalizedEmail = typeof email === 'string' ? email.trim().toLowerCase() : '';
  if (name.length < 2 || name.length > 200 || /[\u0000-\u001f]/.test(name)
    || !['BPR', 'BPRS'].includes(institutionKind)
    || normalizedEmail.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(normalizedEmail)
    || typeof password !== 'string'
    || Buffer.byteLength(password, 'utf8') < 12
    || Buffer.byteLength(password, 'utf8') > 1024) {
    throw new Error('Invalid initial setup');
  }
  return { name, institutionKind, email: normalizedEmail, password };
}

// Use only with a trusted local PostgreSQL connection and an open transaction.
export async function initializeInstitutionInTransaction(client, setup, {authorize = () => {}} = {}) {
  const { name, institutionKind, email, password } = validateSetup(setup);
  await client.query('SELECT pg_advisory_xact_lock(8472932)');
  authorize();
  const existing = await client.query(
    'SELECT (SELECT count(*)::int FROM institutions) AS institutions, ' +
    '(SELECT count(*)::int FROM users) AS users',
  );
  if (existing.rows[0].institutions !== 0 || existing.rows[0].users !== 0) {
    throw new Error('Initial setup has already been completed or database is not empty');
  }

  const passwordHash = await hashPassword(password);
  await client.query(
    'INSERT INTO institutions (name, kind) VALUES ($1, $2)',
    [name, institutionKind],
  );
  const account = await client.query(
    "INSERT INTO users (email, status, password_hash) VALUES ($1, 'active', $2) RETURNING id",
    [email, passwordHash],
  );
  const userId = account.rows[0].id;
  await client.query(
    "INSERT INTO user_roles (user_id, role, assigned_by) VALUES ($1, 'SUPER_ADMIN', $1)",
    [userId],
  );
  await client.query(
    'INSERT INTO role_change_events (actor_user_id, target_user_id, role, action, source) ' +
    "VALUES ($1, $1, 'SUPER_ADMIN', 'GRANT', 'BOOTSTRAP')",
    [userId],
  );
  // Bootstrap and default baseline are committed atomically.
  const seeded=await client.query('SELECT ensure_referenced_control_catalog($1) AS version_id',[userId]);
  if(!seeded.rows[0].version_id)throw new Error('Could not initialize internal baseline catalog');
  return { userId, email, institutionName: name, institutionKind };
}

export async function bootstrapInstitution(pool, setup, {authorize = () => {}} = {}) {
  validateSetup(setup);
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    const result = await initializeInstitutionInTransaction(client, setup, {authorize});
    // Recheck the authorization under the same transaction before committing.
    authorize();
    await client.query('COMMIT');
    return result;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
}

// The reservation is process-local. PostgreSQL still serializes all bootstrap
// attempts, including existing CLI invocations and other processes.
export async function bootstrapWithSetupAuthorization(pool, setup, authorization, code) {
  const reservation = authorization.reserve(code);
  try {
    const result = await bootstrapInstitution(pool, setup, {authorize: reservation.authorize});
    reservation.committed();
    return result;
  } finally {
    reservation.release();
  }
}
