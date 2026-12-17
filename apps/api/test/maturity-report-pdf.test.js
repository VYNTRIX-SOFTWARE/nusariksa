import assert from 'node:assert/strict';
import {test} from 'node:test';
import {makeMaturityPdf} from '../src/maturity-report-pdf.js';
import {calculateMaturitySummary} from '../src/maturity-assessments.js';

function fixture(status='in_progress',levels=[0,null],method='minimum'){
  const domains=levels.map((level,i)=>({code:'D'+i,title:'Domain '+i,level,
    revision:level===null?0:1,justification:level===null?'':'Bukti telah diperiksa.',
    criteria:Array.from({length:6},(_,level)=>({level,criterion:'Kriteria '+level})),
    evidenceId:null}));
  return {institution:{name:'BPR Contoh',kind:'BPR'},generatedAt:'2026-12-17T00:00:00Z',
    assessment:{id:'11111111-1111-4111-8111-111111111111',title:'Maturitas internal',
      periodStart:'2026-01-01',periodEnd:'2026-12-31',model:{code:'MAT',title:'Rubrik TI',
        version:1,methodologyReference:'Metodologi internal'},review:{status,submissionCycle:1},
      summary:calculateMaturitySummary(domains,method),domains},history:[]};
}
const render=x=>makeMaturityPdf(x).toString('latin1');
test('PDF maturitas membedakan level nol, domain kosong dan status final',()=>{
  const partial=render(fixture());
  assert.match(partial,/PRATINJAU INTERNAL/);
  assert.match(partial,/Hasil: Level 0/);
  assert.match(partial,/Hasil: Belum dinilai/);
  assert.match(partial,/Level agregat belum tersedia/);
  assert.doesNotMatch(partial,/FINAL INTERNAL/);
  for(const status of ['in_progress','submitted','changes_requested'])
    assert.doesNotMatch(render(fixture(status,[0,5])),/FINAL INTERNAL/);
  const final=render(fixture('approved',[0,5]));
  assert.match(final,/FINAL INTERNAL/);
  assert.match(final,/Hasil agregat: Level 0/);
  assert.match(final,/BUKAN PENILAIAN RESMI OJK/);
  assert.doesNotMatch(render(fixture('approved',[0,null])),/FINAL INTERNAL/);
  assert.match(render(fixture('approved',[1,5],'mean_floor')),/Hasil agregat: Level 3/);
});
test('PDF maturitas membawa bukti dan riwayat, serta menangani catatan panjang',()=>{
  const report=fixture('approved',[1,5]);
  report.assessment.domains[0].justification='Catatan pemeriksaan '.repeat(95)+'AKHIR CATATAN';
  report.assessment.domains[0].evidenceId='22222222-2222-4222-8222-222222222222';
  report.assessment.domains[0].evidenceFileName='bukti (uji).pdf';
  report.history=[{action:'APPROVED',submission_cycle:1,note:'Disetujui pemeriksa.',
    occurred_at:new Date('2026-12-17T01:00:00Z')}];
  const pdf=render(report);
  assert.match(pdf,/^%PDF-1.4/);
  assert.match(pdf,/AKHIR CATATAN/);
  assert.match(pdf,/Referensi bukti/);
  assert.match(pdf,/Disetujui pemeriksa\./);
  assert.match(pdf,/2026-12-17T01:00:00.000Z/);
  assert.match(pdf,/PENGESAHAN INTERNAL/);
  assert.ok(Number(/\/Count (\d+)/.exec(pdf)[1])>=3);
});
