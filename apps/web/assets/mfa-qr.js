import qrcode from './qrcode-generator.js';

// The URI returned by the authenticated enrollment endpoint is already
// percent-encoded ASCII. Draw in memory, with no URL, network or data URI.
export function drawTotpQr(canvas, uri) {
  if (typeof uri !== 'string' || !/^otpauth:\/\/totp\/[\x21-\x7e]+$/.test(uri) || uri.length > 2048) throw new Error('Invalid TOTP URI');
  const qr = qrcode(0, 'M');
  qr.addData(uri, 'Byte');
  qr.make();
  const count = qr.getModuleCount(), quiet = 4, scale = 5;
  const size = (count + quiet * 2) * scale;
  canvas.width = size; canvas.height = size;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('QR canvas unavailable');
  ctx.fillStyle = '#ffffff'; ctx.fillRect(0, 0, size, size);
  ctx.fillStyle = '#000000';
  for (let row = 0; row < count; row++) {
    for (let col = 0; col < count; col++) {
      if (qr.isDark(row, col)) ctx.fillRect((col + quiet) * scale, (row + quiet) * scale, scale, scale);
    }
  }
}
export function clearTotpQr(canvas) {
  // Reset backing bitmap as well as hiding the visual.
  canvas.width = 1; canvas.height = 1; canvas.hidden = true;
}
