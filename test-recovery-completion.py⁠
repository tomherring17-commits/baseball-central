"""Offline test of production receipt CLI and operating-mode workflow step."""
import copy, json, os, pathlib, subprocess, sys, tempfile, unittest
import yaml
ROOT=pathlib.Path(__file__).resolve().parent
WORKFLOW=yaml.safe_load((ROOT/'.github/workflows/publish.yml').read_text())['jobs']
class Recovery(unittest.TestCase):
 def test_transition(self):
  with tempfile.TemporaryDirectory() as tmp:
   root=pathlib.Path(tmp); backup=root/'baseball-backup'; backup.mkdir()
   state=backup/'labour-status.json'; receipt=backup/'recovery-complete.json'
   def put(p,v): p.parent.mkdir(parents=True,exist_ok=True); p.write_text(json.dumps(v)+'\n')
   put(state,{'status':'recovery','timestamp':'2026-12-04T12:00:00+00:00','lockout_start':'2026-12-02T05:01:00+00:00','source':'fixture'})
   stage=backup/'verified-cache/generations/stage.fixture'; inner='12345678-1234-1234-1234-123456789abc'; p=stage/'refresh-cache/generations'/inner; p.mkdir(parents=True)
   (backup/'verified-cache/current').write_text('stage.fixture'); (stage/'refresh-cache/current').write_text(inner)
   teams=set(range(108,122))|set(range(133,148))|{158}; members={str(t):{'id':t,'team':t,'pending':False} for t in teams}; stamp=900000000
   roster={'clubs':[{'id':t} for t in teams],'official':members,'projected':copy.deepcopy(members),'warnings':[],'updated':stamp}; stats={'rosterUpdated':stamp,'sourceStatus':{'fixture':{'mode':'fresh'}}}; refresh={k:stamp for k in ('roster','external','stats')}
   put(p/'roster-snapshot.json',roster); put(p/'statistics-snapshot.json',stats); put(p/'refresh-state.json',refresh); (stage/'diagnostics-report.txt').write_text('VALIDATION: 0 structural errors')
   def cli(action): return subprocess.run([sys.executable,str(ROOT/'recovery-completion.py'),action,str(backup), 'a'*40,'fixture/1'],capture_output=True,text=True)
   self.assertNotEqual(cli('check').returncode,0)
   for label,filename,bad,good in [('incomplete clubs','roster-snapshot.json',dict(roster,clubs=[]),roster),('pending agreement','roster-snapshot.json',dict(roster,projected={**members,'108':dict(members['108'],pending=True)}),roster),('degraded statistics','statistics-snapshot.json',dict(stats,sourceStatus={'fixture':{'mode':'fallback'}}),stats),('stale refresh','refresh-state.json',dict(refresh,stats=0),refresh)]:
    put(p/filename,bad); self.assertNotEqual(cli('record').returncode,0,label); self.assertFalse(receipt.exists()); put(p/filename,good); print('PASS recovery rejects '+label)
   gate=WORKFLOW['complete-recovery']['if']; self.assertIn("needs.deploy.result == 'success'",gate); self.assertIn('deploy',WORKFLOW['complete-recovery']['needs']); self.assertFalse(receipt.exists()); print('PASS deployment gate configuration (static check)')
   result=cli('record'); self.assertEqual(result.returncode,0,result.stderr); self.assertEqual(cli('check').returncode,0); print('PASS successful receipt and subsequent receipt check')
   original=state.read_bytes(); put(state,dict(json.loads(original),source='changed')); self.assertNotEqual(cli('check').returncode,0); state.write_bytes(original); self.assertEqual(cli('check').returncode,0); print('PASS receipt bound to saved labour evidence')
if __name__=='__main__': unittest.main(verbosity=2)
