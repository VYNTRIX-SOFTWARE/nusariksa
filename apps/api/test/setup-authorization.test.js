import assert from 'node:assert/strict';
import {test} from 'node:test';
import {issueSetupAuthorization, SetupAuthorizationError} from '../src/setup-authorization.js';

const rejectsCode = (fn, code) => assert.throws(fn,
  error => error instanceof SetupAuthorizationError && error.code === code);

test('setup codes have 256 bits of randomness and are independently issued', () => {
  const a = issueSetupAuthorization(), b = issueSetupAuthorization();
  assert.match(a.code, /^[a-f0-9]{64}$/);
  assert.notEqual(a.code, b.code);
  assert.equal(a.expiresAt > Date.now(), true);
});
test('setup authorization serializes attempts and cannot be replayed after commit', () => {
  const auth = issueSetupAuthorization();
  const reservation = auth.reserve(auth.code);
  rejectsCode(() => auth.reserve(auth.code), 'BUSY');
  reservation.authorize();
  reservation.committed();
  rejectsCode(() => auth.reserve(auth.code), 'CLOSED');
  rejectsCode(() => reservation.authorize(), 'CLOSED');
});
test('failed transaction releases reservation but stale handle cannot authorize another', () => {
  const auth = issueSetupAuthorization();
  const first = auth.reserve(auth.code);
  first.release();
  const second = auth.reserve(auth.code);
  rejectsCode(() => first.authorize(), 'STALE');
  rejectsCode(() => first.committed(), 'STALE');
  first.release();
  second.authorize();
  second.committed();
  rejectsCode(() => auth.reserve(auth.code), 'CLOSED');
});
test('expiry applies at reservation and again at pre-commit authorization', () => {
  let now = 100;
  const auth = issueSetupAuthorization({clock: () => now, ttlMs: 10});
  const reservation = auth.reserve(auth.code);
  now = 110;
  rejectsCode(() => reservation.authorize(), 'CLOSED');
  reservation.release();
  rejectsCode(() => auth.reserve(auth.code), 'CLOSED');
});
test('completed database commit consumes reservation even across expiry boundary', () => {
  let now = 100;
  const auth = issueSetupAuthorization({clock: () => now, ttlMs: 10});
  const reservation = auth.reserve(auth.code);
  reservation.authorize();
  now = 111;
  reservation.committed();
  rejectsCode(() => auth.reserve(auth.code), 'CLOSED');
});
test('incorrect code budget and explicit revocation fail closed', () => {
  const auth = issueSetupAuthorization({maxAttempts: 2});
  rejectsCode(() => auth.reserve('invalid'), 'INVALID');
  rejectsCode(() => auth.reserve('invalid'), 'INVALID');
  rejectsCode(() => auth.reserve(auth.code), 'CLOSED');
  const other = issueSetupAuthorization();
  const reservation = other.reserve(other.code);
  other.revoke();
  rejectsCode(() => reservation.authorize(), 'CLOSED');
});
test('rejects invalid lifetime and attempt settings', () => {
  for (const options of [{ttlMs: 0}, {ttlMs: 600001}, {maxAttempts: 0}, {maxAttempts: 9}])
    assert.throws(() => issueSetupAuthorization(options), TypeError);
});
