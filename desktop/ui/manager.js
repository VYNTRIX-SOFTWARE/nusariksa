'use strict';
const invoke=(command,args)=>window.__TAURI__.core.invoke(command,args);
const status=document.getElementById('status');
const buttons=[...document.querySelectorAll('[data-action]')];
let busy=false,available=false;
const labels={Running:'Berjalan',Stopped:'Berhenti',StartPending:'Memulai',StopPending:'Menghentikan',Paused:'Dijeda',Missing:'Tidak ditemukan',Unknown:'Tidak diketahui'};
function sync(){for(const b of buttons)b.disabled=busy||!available;document.getElementById('refresh').disabled=busy;}
async function refresh(){
  try{
    const s=JSON.parse(await invoke('manager_status'));
    if(!['server','standalone'].includes(s.mode))throw Error('Mode tidak valid');
    document.getElementById('mode').textContent='Mode instalasi: '+s.mode;
    document.getElementById('application').textContent=labels[s.application]||'Tidak diketahui';
    document.getElementById('database').textContent=labels[s.database]||'Tidak diketahui';
    available=true;
  }catch{available=false;document.getElementById('mode').textContent='Status instalasi tidak tersedia.';}
  sync();
}
for(const b of buttons)b.addEventListener('click',async()=>{
  if(busy||!available)return;
  busy=true;sync();status.textContent='Ikuti konfirmasi Windows dan instruksi pada konsol administrator.';
  try{await invoke('manager_action',{action:b.dataset.action});status.textContent='Operasi selesai. Periksa hasil pada konsol administrator.';}
  catch(e){status.textContent=typeof e==='string'?e:'Operasi gagal.';}
  finally{busy=false;await refresh();}
});
document.getElementById('refresh').addEventListener('click',refresh);
sync();refresh();
