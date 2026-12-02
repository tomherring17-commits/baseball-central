"""Conservative completion receipt for the configured labour dispute."""
import hashlib, json, pathlib, re, sys, datetime, math

def read(p): return json.loads(p.read_text())
def digest(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def eligible(root):
    state=read(root/'labour-status.json')
    if state['status']!='recovery': raise ValueError('Not in recovery')
    cache=root/'verified-cache'
    outer=(cache/'current').read_text().strip()
    if not re.fullmatch(r'stage\.[a-zA-Z0-9]+',outer): raise ValueError('Invalid outer pointer')
    stage=cache/'generations'/outer
    inner=(stage/'refresh-cache/current').read_text().strip()
    if not re.fullmatch(r'[a-fA-F0-9-]{36}',inner): raise ValueError('Invalid inner pointer')
    p=stage/'refresh-cache/generations'/inner
    roster=read(p/'roster-snapshot.json'); stats=read(p/'statistics-snapshot.json'); refresh=read(p/'refresh-state.json')
    teams=set(range(108,122))|set(range(133,148))|{158}
    if len(roster['clubs'])!=30 or {c['id'] for c in roster['clubs']}!=teams: raise ValueError('Incomplete clubs')
    for key in ('official','projected'):
        members=roster[key]
        if {m['team'] for m in members.values()}!=teams or any(str(m['id'])!=k or m['pending'] for k,m in members.items()): raise ValueError('Incomplete membership or pending agreement')
    if {k:m['team'] for k,m in roster['official'].items()}!={k:m['team'] for k,m in roster['projected'].items()}: raise ValueError('Official/projected mismatch')
    if any(not w.startswith('Suppressed older/conflicting external evidence ') for w in roster['warnings']): raise ValueError('Unresolved roster warning')
    stamp=datetime.datetime.fromisoformat(state['timestamp']).timestamp()-978307200
    if not all(type(x) in (int,float) and math.isfinite(x) and x>=stamp for x in (roster['updated'],refresh['roster'],refresh['external'],refresh['stats'])): raise ValueError('Refresh not verified after recovery announcement')
    if stats['rosterUpdated']!=roster['updated'] or not stats['sourceStatus'] or any(v['mode'] not in ('fresh','historical-cache','active-cache') for v in stats['sourceStatus'].values()): raise ValueError('Degraded or mismatched statistics')
    if 'VALIDATION: 0 structural errors' not in (stage/'diagnostics-report.txt').read_text(): raise ValueError('Structural errors')
    return {'schema':1,'state_sha256':digest(root/'labour-status.json'),'generation':outer,'refresh_generation':inner}

def completed(state, receipt):
    try:
        r=read(receipt)
        return read(state)['status']=='recovery' and r['schema']==1 and r['state_sha256']==digest(state) and bool(re.fullmatch(r'[0-9a-f]{40}',r['backup_commit'])) and bool(r['deployment_id'])
    except (OSError,ValueError,KeyError,TypeError): return False

if __name__=='__main__':
    root=pathlib.Path(sys.argv[2])
    if sys.argv[1]=='check':
        sys.exit(0 if completed(root/'labour-status.json',root/'recovery-complete.json') else 1)
    if sys.argv[1]=='record':
        receipt=eligible(root)
        receipt.update(backup_commit=sys.argv[3],deployment_id=sys.argv[4])
        (root/'recovery-complete.json').write_text(json.dumps(receipt,indent=2)+'\n')
        print('RECOVERY COMPLETE: normal mode enabled for next refresh')
