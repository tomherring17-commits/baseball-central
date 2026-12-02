"""Exercise actual workflow steps in disposable local Git repositories; no production writes."""
import os, pathlib, subprocess, tempfile, textwrap, json, datetime, unittest, shutil
ROOT=pathlib.Path(__file__).resolve().parent

def step(name):
    lines=(ROOT/'.github/workflows/publish.yml').read_text().splitlines()
    i=lines.index('      - name: '+name)+2
    out=[]
    while i<len(lines) and (not lines[i].strip() or lines[i].startswith('          ')):
        out.append(lines[i]); i+=1
    return textwrap.dedent('\n'.join(out))

class Integration(unittest.TestCase):
    def test_workflow_persistence(self):
        with tempfile.TemporaryDirectory() as d:
            p=pathlib.Path(d); backup=p/'baseball-backup'; backup.mkdir(); work=p/'work'; work.mkdir()
            env=dict(os.environ,RUNNER_TEMP=d,GITHUB_ENV=str(p/'env'))
            def run(args,cwd=work,check=True):
                return subprocess.run(args,cwd=cwd,env=env,check=check,text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
            def git(*args,cwd=backup): return run(['git',*args],cwd)
            git('init','--bare',str(p/'remote.git'),cwd=p); git('init'); git('remote','add','origin',str(p/'remote.git'))
            now=datetime.datetime.now(datetime.timezone.utc)
            old={'status':'lockout','timestamp':(now-datetime.timedelta(days=2)).isoformat(),'source':'fixture'}
            new=dict(old,lockout_start=old['timestamp'],status='recovery',timestamp=(now-datetime.timedelta(days=1)).isoformat())
            (backup/'labour-status.json').write_text(json.dumps(old)); git('add','.'); git('-c','user.name=Test','-c','user.email=test@example.invalid','commit','-m','seed'); git('push','origin','HEAD:refs/heads/persistent-data')
            detector=work/'labour-status.py'
            detector.write_text('import pathlib,sys\npathlib.Path(sys.argv[2]).write_text('+repr(json.dumps(new))+')\n')
            def determine(expected):
                (p/'env').write_text(''); result=run(['bash','-e','-c',step('Determine labour operating mode')]); self.assertIn('SELECTED LABOUR MODE: '+expected,result.stdout); self.assertIn('BC_LABOUR_MODE='+expected,(p/'env').read_text().splitlines()); self.assertIn('BC_LOCKOUT_DAY='+datetime.datetime.fromisoformat(old['timestamp']).astimezone(__import__('zoneinfo').ZoneInfo('America/New_York')).date().isoformat(),(p/'env').read_text().splitlines()); env['BC_LABOUR_MODE']=expected
            determine('recovery'); run(['bash','-e','-c',step('Save independent labour status')]); self.assertEqual(run(['bash','-c','exit 1'],check=False).returncode,1)
            self.assertEqual(json.loads(git('--git-dir='+str(p/'remote.git'),'show','refs/heads/persistent-data:labour-status.json',cwd=p).stdout),new)
            shutil.rmtree(work/'depth-cache'); (p/'labour-status.json').unlink(); detector.write_text('raise SystemExit(1)\n'); determine('recovery')
            self.assertEqual(json.loads((p/'labour-status.json').read_text()),new)
            detector.write_text('import pathlib,sys\npathlib.Path(sys.argv[2]).write_text('+repr(json.dumps(old))+')\n'); determine('recovery')
            self.assertEqual(json.loads((p/'labour-status.json').read_text()),new)
            print('PASS independent save before simulated failure; durable restore; detector failure and regression protection')

if __name__=='__main__': unittest.main(verbosity=2)
