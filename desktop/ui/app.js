'use strict';
const form = document.getElementById('connection');
const address = document.getElementById('address');
const connect = document.getElementById('connect');
const local = document.getElementById('local');
const status = document.getElementById('status');
const startup = document.getElementById('startup');
const details = document.getElementById('connection-details');
const startupStatus = document.getElementById('startup-status');
let clientOnly = false;
let localOrigin = '';
let connecting = false;
const invoke = (command, args) => window.__TAURI__.core.invoke(command, args);
function showConnection(message = '') {
  startup.hidden = true;
  details.hidden = false;
  status.textContent = message;
}
async function openServer(value, automatic = false) {
  if (connecting || !value) return;
  connecting = true;
  connect.disabled = true;
  local.disabled = true;
  address.disabled = true;
  if (automatic) {
    startupStatus.textContent = 'Memeriksa kesiapan server NusaRiksa…';
  } else {
    status.textContent = 'Memeriksa koneksi…';
  }
  try {
    await invoke('connect_server', { address: value });
    status.textContent = '';
  } catch (error) {
    showConnection(typeof error === 'string' ? error : 'Koneksi gagal. Silakan coba lagi.');
  } finally {
    connecting = false;
    connect.disabled = false;
    local.disabled = clientOnly || !localOrigin;
    address.disabled = false;
  }
}
local.addEventListener('click', () => {
  if (clientOnly || connecting || !localOrigin) return;
  address.value = localOrigin;
  void openServer(localOrigin);
});
form.addEventListener('submit', (event) => {
  event.preventDefault();
  if (!connect.disabled) void openServer(address.value.trim());
});
async function initialize() {
  try {
    clientOnly = await invoke('client_installation');
  } catch {
    showConnection('Jenis instalasi tidak dapat dibaca. Hubungi administrator TI.');
    return;
  }
  if (clientOnly) {
    local.hidden = true;
    address.placeholder = 'https://server.lembaga';
    document.getElementById('connection-hint').textContent = 'Masukkan alamat HTTPS server NusaRiksa yang diberikan administrator TI.';
  }
  let value = '';
  let warning = '';
  try {
    if (!clientOnly) localOrigin = await invoke('saved_origin', {localOnly: true});
    value = await invoke('saved_origin');
  } catch {
    // A corrupt per-user preference must not prevent using the protected
    // installed local origin, and a client must never guess a remote host.
    value = localOrigin;
    warning = 'Konfigurasi lama tidak tersedia. Masukkan alamat server kembali.';
  }
  address.value = value;
  form.dataset.initialized = 'true';
  if (value) {
    await openServer(value, true);
  } else {
    showConnection(warning);
    connect.disabled = false;
    local.disabled = clientOnly || !localOrigin;
    address.focus();
  }
}
void initialize();
