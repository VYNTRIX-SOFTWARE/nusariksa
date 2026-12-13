'use strict';
const form = document.getElementById('connection');
const address = document.getElementById('address');
const connect = document.getElementById('connect');
const local = document.getElementById('local');
const status = document.getElementById('status');
let clientOnly = false;
let localOrigin = '';
const invoke = (command, args) => window.__TAURI__.core.invoke(command, args);
local.addEventListener('click', () => { address.value = localOrigin; address.focus(); });
form.addEventListener('submit', async (event) => {
  event.preventDefault();
  if (connect.disabled) return;
  connect.disabled = true;
  local.disabled = true;
  address.disabled = true;
  status.textContent = 'Memeriksa koneksi…';
  try {
    await invoke('connect_server', { address: address.value });
    status.textContent = '';
  } catch (error) {
    status.textContent = typeof error === 'string' ? error : 'Koneksi gagal. Silakan coba lagi.';
  } finally {
    connect.disabled = false;
    local.disabled = clientOnly;
    address.disabled = false;
  }
});
async function initialize() {
  try {
    clientOnly = await invoke('client_installation');
  } catch {
    status.textContent = 'Jenis instalasi tidak dapat dibaca.';
    return;
  }
  if (clientOnly) {
    local.hidden = true;
    address.value = '';
    address.placeholder = 'https://server.lembaga';
    document.getElementById('connection-hint').textContent = 'Masukkan alamat HTTPS server NusaRiksa yang diberikan administrator TI.';
  }
  try {
    if (!clientOnly) localOrigin = await invoke('saved_origin', {localOnly: true});
    const value = await invoke('saved_origin');
    if (address.value === '' && !address.disabled) address.value = value;
  } catch {
    status.textContent = 'Konfigurasi lama tidak tersedia. Masukkan alamat server kembali.';
  }
  form.dataset.initialized = 'true';
  connect.disabled = false;
  local.disabled = clientOnly;
}
initialize();
