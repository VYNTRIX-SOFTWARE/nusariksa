import {userHasPermission} from './authorization.js';
import {getMaturityAssessmentInTransaction} from './maturity-assessments.js';
import {listMaturityReviewHistory} from './maturity-assessment-reviews.js';
import {MaturityError} from './maturity-models.js';
import {createProfessionalReport} from './report-pdf-engine.js';

const STATUSES={in_progress:'Dikerjakan',submitted:'Menunggu pemeriksaan',
  changes_requested:'Perlu perbaikan',approved:'Disetujui internal'};
const ACTIONS={SUBMITTED:'Diajukan',APPROVED:'Disetujui',CHANGES_REQUESTED:'Dikembalikan'};
const value=x=>x==null||x===''?'Belum dicatat':String(x);
const date=x=>x instanceof Date?x.toISOString():value(x);

export async function buildMaturityReportInTransaction(db,{actorId,assessmentId}){
  if(!await userHasPermission(db,actorId,'reports:read'))
    throw new MaturityError(403,'Forbidden');
  const assessment=await getMaturityAssessmentInTransaction(db,{actorId,id:assessmentId});
  const institution=await db.query(
    'SELECT i.name,i.kind FROM maturity_assessments a '+
    'JOIN users u ON u.id=$1 AND u.institution_id=a.institution_id '+
    'JOIN institutions i ON i.id=a.institution_id WHERE a.id=$2',
    [actorId,assessmentId]);
  if(institution.rowCount!==1)throw new MaturityError(404,'Maturity assessment not found');
  const history=await listMaturityReviewHistory(db,{actorId,assessmentId});
  return {assessment,institution:institution.rows[0],history:history.events,
    generatedAt:new Date().toISOString()};
}

export async function getMaturityReport(pool,args){
  const db=await pool.connect();
  try{
    await db.query('BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY');
    const report=await buildMaturityReportInTransaction(db,args);
    await db.query('COMMIT');
    return report;
  }catch(error){await db.query('ROLLBACK');throw error;}
  finally{db.release();}
}

export function makeMaturityPdf(report){
  const a=report.assessment,s=a.summary;
  const final=a.review.status==='approved'&&s.complete;
  const status=final?'FINAL INTERNAL':'PRATINJAU INTERNAL';
  const doc=createProfessionalReport({status,header:'PENILAIAN MATURITAS TI',
    footer:'MATURITAS INTERNAL - BUKAN PENILAIAN RESMI OJK'});
  const P=doc.palette;
  doc.y=118;
  doc.paragraph('Laporan Penilaian Maturitas TI',{size:25,bold:true,leading:32,after:20});
  doc.badge(status,final?P.GREEN:P.AMBER);
  doc.labelValue('Lembaga',value(report.institution.name));
  doc.labelValue('Jenis lembaga',value(report.institution.kind));
  doc.labelValue('Judul',a.title);
  doc.labelValue('Periode',a.periodStart+' s.d. '+a.periodEnd);
  doc.labelValue('Model',a.model.code+' / '+a.model.title+' / v'+a.model.version);
  doc.labelValue('Metodologi',value(a.model.methodologyReference));
  doc.labelValue('Metode agregasi',s.methodLabel);
  doc.labelValue('Status penilaian',STATUSES[a.review.status]??value(a.review.status));
  doc.space(12);doc.ensure(85);
  doc.metric('DOMAIN',String(s.totalDomains),44,155);
  doc.metric('SUDAH DINILAI',String(s.assessedDomains),211,155);
  doc.metric('LEVEL INTERNAL',s.complete?String(s.overallLevel):'-',378,173);
  doc.y+=90;
  doc.paragraph('Rubrik internal, bukan penilaian keamanan siber PADK atau pengesahan OJK.',{size:10,bold:true,fill:P.RED});
  doc.newPage();doc.section('Ringkasan penilaian',1);
  doc.labelValue('ID asesmen',a.id);
  doc.labelValue('Waktu unduh (UTC)',report.generatedAt);
  doc.labelValue('Siklus pengajuan',a.review.submissionCycle);
  doc.labelValue('Level agregat',s.complete?'Level '+s.overallLevel:'Belum tersedia');
  doc.paragraph(s.complete?'Seluruh domain telah dinilai.':'Level agregat tersedia setelah seluruh domain dinilai.',{size:10,after:12});
  for(let level=0;level<=5;level++)
    doc.bar('Level '+level,a.domains.filter(d=>d.level===level).length,s.totalDomains);
  doc.bar('Belum dinilai',s.unassessedDomains,s.totalDomains,P.MUTED);
  doc.section('Rincian domain',2);
  for(const [i,d] of a.domains.entries()){
    const criterion=d.criteria.find(c=>c.level===d.level);
    doc.listItem(String(i+1).padStart(2,'0'),d.code+' / '+d.title,
      d.level===null?'Belum dinilai':d.justification,
      {status:d.level===null?'Belum dinilai':'Level '+d.level+' | Revisi '+d.revision,
        source:criterion?'Kriteria level '+d.level+': '+criterion.criterion:''});
    if(d.evidenceId)doc.paragraph('Referensi bukti: '+value(d.evidenceFileName)+' / '+d.evidenceId,
      {size:9,fill:P.MUTED,after:8});
  }
  doc.newPage();doc.section('Riwayat pemeriksaan',3);
  if(!report.history.length)doc.paragraph('Belum ada pengajuan atau keputusan.');
  else for(const e of report.history){
    doc.labelValue('Siklus '+e.submission_cycle,ACTIONS[e.action]??value(e.action));
    doc.labelValue('Waktu (UTC)',date(e.occurred_at));
    doc.paragraph('Catatan: '+value(e.note),{size:10,after:12});
  }
  doc.section('Kesimpulan',4);
  doc.paragraph(s.complete?'Hasil agregat: Level '+s.overallLevel+' ('+s.methodLabel+').':
    'Penilaian belum lengkap. Level agregat belum tersedia.',{size:11,after:12});
  doc.paragraph(final?'Hasil telah disetujui pemeriksa internal.':'Hasil belum mendapat persetujuan akhir pemeriksa.',{size:10,after:12});
  doc.section('Pengesahan internal',5);
  doc.paragraph('Diisi sesuai kewenangan lembaga. Tanda tangan dan persetujuan Direksi tidak diterbitkan oleh aplikasi.',{size:9,after:15});
  doc.ensure(105);
  doc.rect(44,doc.y,242,90,P.LIGHT,P.BORDER);
  doc.rect(299,doc.y,252,90,P.LIGHT,P.BORDER);
  doc.text(58,doc.y+20,'DISUSUN / DIPERIKSA',{size:9,bold:true});
  doc.text(313,doc.y+20,'DISETUJUI SESUAI KEWENANGAN',{size:9,bold:true});
  doc.text(58,doc.y+73,'Nama / tanggal / tanda tangan',{size:8,fill:P.MUTED});
  doc.text(313,doc.y+73,'Nama / tanggal / tanda tangan',{size:8,fill:P.MUTED});
  doc.y+=100;
  return doc.finish();
}
