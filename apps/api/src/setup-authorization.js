import { randomBytes, createHash, timingSafeEqual } from 'node:crypto';

const hash = value => createHash('sha256').update(value, 'utf8').digest();

export class SetupAuthorizationError extends Error {
  constructor(code) {
    super('Initial setup authorization rejected');
    this.code = code;
  }
}

// Process-local authorization; this module does not expose an HTTP endpoint.
// The caller must retain the database advisory lock through commit.
export function issueSetupAuthorization({ clock = Date.now, ttlMs = 600000, maxAttempts = 8 } = {}) {
  if (!Number.isSafeInteger(ttlMs) || ttlMs < 1 || ttlMs > 600000
    || !Number.isSafeInteger(maxAttempts) || maxAttempts < 1 || maxAttempts > 8) {
    throw new TypeError('Invalid setup authorization configuration');
  }
  const code = randomBytes(32).toString('hex');
  const digest = hash(code);
  const expiresAt = clock() + ttlMs;
  let attempts = 0, active = null, consumed = false, revoked = false;

  function assertAvailable() {
    if (revoked || consumed || clock() >= expiresAt) throw new SetupAuthorizationError('CLOSED');
  }

  function reserve(candidate) {
    assertAvailable();
    if (typeof candidate !== 'string' || !/^[a-f0-9]{64}$/.test(candidate)
      || !timingSafeEqual(hash(candidate), digest)) {
      if (++attempts >= maxAttempts) revoked = true;
      throw new SetupAuthorizationError('INVALID');
    }
    if (active) throw new SetupAuthorizationError('BUSY');
    const reservation = Symbol('setup');
    active = reservation;
    return {
      authorize() {
        assertAvailable();
        if (active !== reservation) throw new SetupAuthorizationError('STALE');
      },
      committed() {
        // A successful database commit consumes authorization even if the clock
        // crossed expiry after the final pre-commit check.
        if (active !== reservation) throw new SetupAuthorizationError('STALE');
        consumed = true;
        active = null;
      },
      release() {
        if (active === reservation) active = null;
      },
    };
  }

  return {
    code, expiresAt, reserve,
    revoke() { revoked = true; },
  };
}
