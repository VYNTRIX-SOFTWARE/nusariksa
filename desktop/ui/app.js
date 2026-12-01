'use strict';
const form = document.getElementById('connection');
const address = document.getElementById('address');
const connect = document.getElementById('connect');
const local = document.getElementById('local');
const status = document.getElementById('status');
const invoke = (command, args) => window.__TAURI__.core.invoke(command, args);
local.addEventListener('click', () => { address.value = 'http://localhost:3000'; address.focus(); });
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
    local.disabled = false;
    address.disabled = false;
  }
});
invoke('saved_origin').then(value => { if(address.value === 'http://localhost:3000' && !address.disabled) address.value = value; }).catch(() => {
  status.textContent = 'Konfigurasi lama tidak tersedia. Masukkan alamat server kembali.';
}).finally(() => {
  form.dataset.initialized = 'true';
  connect.disabled = false;
  local.disabled = false;
});
