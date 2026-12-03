"""Publish Savant rows from the same verified generation as the app feed."""
import base64, json, math, pathlib, re, os, tempfile

def require(ok, message):
    if not ok: raise ValueError(message)

def number(x):
    return type(x) in (int, float) and math.isfinite(x)

def read(path): return json.loads(path.read_bytes())

def build(root):
    cache = root / 'depth-cache'
    outer = (cache/'current').read_text().strip()
    require(re.fullmatch(r'stage\.[a-zA-Z0-9]+', outer), 'Invalid generation')
    stage = cache/'generations'/outer/'refresh-cache'
    inner = (stage/'current').read_text().strip()
    require(re.fullmatch(r'[a-fA-F0-9-]{36}', inner), 'Invalid refresh generation')
    stats = read(stage/'generations'/inner/'statistics-snapshot.json')
    feed = read(root/'Published/feed.json')
    generation = json.loads(base64.b64decode(feed['files']['likely-lineup'], validate=True))['rosterUpdated']
    require(number(generation) and stats['rosterUpdated']==generation, 'Mixed statistics generation')
    seasons = stats['seasons']
    require(isinstance(seasons,list) and seasons and all(type(y) is int for y in seasons), 'Invalid seasons')
    groups = ('expected hitting','expected pitching','hitter contact','pitcher contact','OAA','sprint')
    status = {}
    for y in seasons:
        for group in groups:
            key = f'Savant|{y}|{group}'
            s = stats['sourceStatus'][key]
            require(number(s['fetched']) and s['mode'] in ('fresh','historical-cache','active-cache','fallback'), 'Invalid source status: '+key)
            status[key] = s
    players = {}
    for key, profile in stats['profiles'].items():
        require(str(profile['member']['id'])==key and int(key)>0, 'Invalid player ID')
        rows=[]
        for row in profile['rows']:
            if row['source']!='Savant': continue
            require(row['player']==int(key) and row['season'] in seasons and row['group'] in groups, 'Invalid Savant row')
            require(isinstance(row['metrics'],dict) and all(number(v) for v in row['metrics'].values()), 'Invalid metric')
            if row['metrics']: rows.append(row)
        if rows: players[key]=rows
    require(players, 'No Savant player statistics')
    return dict(schema=1, rosterUpdated=generation, updated=stats['updated'], seasons=seasons, sourceStatus=status, players=players)

if __name__=='__main__':
    root=pathlib.Path(__file__).resolve().parent
    data=build(root)
    out=root/'site/statcast.json'; out.parent.mkdir(exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=out.parent,delete=False) as f:
        f.write(json.dumps(data,allow_nan=False,separators=(',',':')).encode()); tmp=f.name
    os.replace(tmp,out)
    print(f"STATCAST VALIDATION PASSED: {len(data['players'])} players, {len(data['sourceStatus'])} source datasets")
