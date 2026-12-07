// Only disposable recovery names are accepted. This helper deliberately cannot
// rename the live application database or accept operator-supplied SQL.
export function recoveryNames(id){
  if(typeof id!=='string'||!/^[a-f0-9]{24}$/.test(id))throw Error('Invalid recovery identity');
  return {candidate:'nusariksa_recovery_'+id,active:'nusariksa_recovery_slot_'+id,previous:'nusariksa_recovery_previous_'+id,owner:'nr_recovery_'+id,runtime:'nr_recovery_app_'+id};
}
export async function recoveryLayout(db,id){
  const n=recoveryNames(id);
  const {rows}=await db.query("SELECT d.datname,d.oid::text AS oid,r.rolname AS owner,d.datallowconn AS connectable FROM pg_database d JOIN pg_roles r ON r.oid=d.datdba WHERE d.datname=ANY($1::text[])",[[n.candidate,n.active,n.previous]]);
  if(rows.some(row=>row.owner!==n.owner||!/^[0-9]+$/.test(row.oid)))throw Error('Unexpected recovery database identity');
  return Object.fromEntries(rows.map(row=>[row.datname,row]));
}
function layoutMatches(rows,expected){
  return Object.keys(rows).length===Object.keys(expected).length&&Object.entries(expected).every(([name,oid])=>rows[name]?.oid===oid);
}
export async function assertRecoveryLayout(db,id,expected){
  const rows=await recoveryLayout(db,id);
  if(!layoutMatches(rows,expected))throw Error('Recovery layout mismatch');
  return rows;
}
// The caller holds a dedicated connection to postgres and creates both
// disposable databases itself. PostgreSQL rejects rename with active sessions.
// Never terminate other sessions. Re-read OIDs after each transaction.
export async function swapRecoverySlots(db,id,{candidateOid,oldOid,direction,abort=false}){
  const n=recoveryNames(id);
  if(!/^[0-9]+$/.test(candidateOid)||!/^[0-9]+$/.test(oldOid)||candidateOid===oldOid||!['activate','rollback'].includes(direction))throw Error('Invalid recovery swap');
  const initial={[n.candidate]:candidateOid,[n.active]:oldOid};
  const activated={[n.active]:candidateOid,[n.previous]:oldOid};
  const from=direction==='activate'?initial:activated;
  const to=direction==='activate'?activated:initial;
  const commands=direction==='activate'?
    [[n.active,n.previous],[n.candidate,n.active]]:[[n.active,n.candidate],[n.previous,n.active]];
  await db.query('BEGIN');
  try{
    await db.query("SET LOCAL lock_timeout='5s'");
    await db.query("SET LOCAL statement_timeout='20s'");
    const identity=(await db.query('SELECT current_database() AS db')).rows[0];
    if(identity?.db!=='postgres')throw Error('Recovery administration requires postgres');
    await assertRecoveryLayout(db,id,from);
    // Names are derived from a fixed prefix plus exactly 24 hex characters.
    await db.query('ALTER DATABASE '+commands[0][0]+' RENAME TO '+commands[0][1]);
    if(abort){
      await db.query('ROLLBACK');
      await assertRecoveryLayout(db,id,from);
      return;
    }
    await db.query('ALTER DATABASE '+commands[1][0]+' RENAME TO '+commands[1][1]);
    await assertRecoveryLayout(db,id,to);
    await db.query('COMMIT');
  }catch(error){
    await db.query('ROLLBACK').catch(()=>{});
    throw error;
  }
  await assertRecoveryLayout(db,id,to);
}
