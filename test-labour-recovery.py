"""Offline integration tests for Version 6; no network or production writes."""
import importlib.util, pathlib, tempfile, unittest, json, sys, datetime
from unittest.mock import patch
from contextlib import redirect_stdout
from io import StringIO
spec=importlib.util.spec_from_file_location('labour', pathlib.Path(__file__).with_name('labour-status.py'))
m=importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
urls=[m.INDEX[0]+'/simulated-lockout-ends',m.INDEX[1]+'/simulated-lockout-ends']
class Tests(unittest.TestCase):
 def setUp(self):
  self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
  self.state=pathlib.Path(self.tmp.name)/'state.json'
 def run_case(self, titles, dates=None):
  dates=dates or ['2026-12-04T12:00:00Z','2026-12-04']
  def fetch(url):
   p=m.Page()
   if url in m.INDEX:
    i=m.INDEX.index(url)
    if titles[i] is None: raise OSError('simulated outage')
    p.feed(f'<a href="{urls[i]}">Lockout announcement</a>')
   else:
    i=urls.index(url); title=titles[i]
    if i==0: p.feed('<script type="application/ld+json">'+json.dumps({'@type':'NewsArticle','headline':title,'datePublished':dates[i]})+'</script>')
    else: p.feed('<meta property="og:title" content="'+title+'"><script>'+json.dumps({'PressReleases':{'record':{'url':urls[i],'releaseDate':dates[i]}}})+'</script>')
   return p
  original=m.candidate
  def candidate(title,date,url,lockout_start=m.START): return original(title,date,url,datetime.datetime(2026,12,8,tzinfo=datetime.timezone.utc),lockout_start)
  with patch.object(m,'fetch',fetch),patch.object(m,'candidate',candidate),patch.object(sys,'argv',['labour-status.py','--state',str(self.state)]),redirect_stdout(StringIO()): m.main()
  return json.loads(self.state.read_text())
 def test_both_confirm(self): self.assertEqual(self.run_case(['MLB lockout ends','MLB lockout ends | MLBPA'])['status'],'recovery')
 def test_one_source(self): self.assertEqual(self.run_case(['MLB lockout ends',None])['status'],'lockout')
 def test_tentative(self): self.assertEqual(self.run_case(['MLB lockout ends','Tentative agreement to end lockout'])['status'],'lockout')
 def test_conflicting(self): self.assertEqual(self.run_case(['MLB lockout ends','MLB lockout continues'])['status'],'lockout')
 def test_old(self): self.assertEqual(self.run_case(['MLB lockout ends','MLB lockout ends'],['2025-12-04T12:00:00Z','2025-12-04'])['status'],'lockout')
 def test_outages(self): self.assertEqual(self.run_case([None,None])['status'],'lockout')
 def test_persistence(self):
  first=self.run_case(['MLB lockout ends','MLB lockout ends']); self.assertEqual(first['status'],'recovery'); self.assertEqual(self.run_case([None,None]),first)
 def test_dynamic_start(self):
  start='2026-12-05T05:01:00+00:00'
  self.state.write_text(json.dumps({'status':'lockout','timestamp':start,'source':m.SEED}))
  self.assertEqual(self.run_case(['MLB lockout ends','MLB lockout ends'])['status'],'lockout')
  result=self.run_case(['MLB lockout ends','MLB lockout ends'],['2026-12-06T12:00:00Z','2026-12-06'])
  self.assertEqual(result['status'],'recovery'); self.assertEqual(result['lockout_start'],start)
 def test_alternative_headline(self):
  self.assertEqual(self.run_case(['MLB and MLBPA ratify new collective bargaining agreement','MLB lockout ends'])['status'],'lockout')
if __name__=='__main__': unittest.main(verbosity=2)
