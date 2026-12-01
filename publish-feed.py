import base64,json,pathlib,sys,os,tempfile
root=pathlib.Path(__file__).resolve().parent
source=root/'App/Snapshots'
names='likely-lineup optimal-lineup rotation bullpen injury platoon watch series game-lineup'.split()
files={n:(source/(n+'-snapshot.json')).read_bytes() for n in names}
parsed={n:json.loads(b) for n,b in files.items()}
g=parsed['likely-lineup']['rosterUpdated']
for n in names[:8]:
    if parsed[n]['rosterUpdated']!=g: raise ValueError('Mixed generation: '+n)
for n in ('likely-lineup','optimal-lineup','rotation','bullpen'):
    if len({t['team'] for t in parsed[n]['teams']})!=30: raise ValueError('Incomplete '+n)
out=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else root/'Published/feed.json').resolve();out.parent.mkdir(parents=True,exist_ok=True)
with tempfile.NamedTemporaryFile(dir=out.parent,delete=False) as f:
    tmp=f.name; f.write(json.dumps({'schema':1,'files':{n:base64.b64encode(b).decode() for n,b in files.items()}},sort_keys=True).encode())
os.replace(tmp,out)
print('Published',out)
