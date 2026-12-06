import argparse, json, math, importlib.util
from pathlib import Path
from urllib.parse import urlencode

def load(name):
    spec=importlib.util.spec_from_file_location(name,Path(__file__).with_name(name+'.py'))
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod); return mod

def collect(fetch,year,group):
    rows={}; offset=0; expected=None
    while True:
        blocks=fetch('stats',stats='season',group=group,season=year,sportIds=1,gameType='R',playerPool='ALL',limit=500,offset=offset)['stats']
        if len(blocks)!=1: raise ValueError('Unexpected stats blocks')
        block=blocks[0]; total=int(block['totalSplits']); page=block['splits']
        if expected is None: expected=total
        if total!=expected or not page: raise ValueError('Incomplete or changing pagination')
        for row in page:
            pid=int(row['player']['id'])
            if pid<=0 or pid in rows: raise ValueError(f'Duplicate/invalid player {pid}')
            rows[pid]=row['stat']
        offset+=len(page)
        if offset==total:return rows
        if offset>total:raise ValueError('Pagination overflow')

def reconcile(rows, expected, fields):
    return {f:{'players':sum(int(s[f]) for s in rows.values()),'teams':int(expected[f])} for f in fields if sum(int(s[f]) for s in rows.values())!=int(expected[f])}

def coverage(rows, official, field):
    missing=[]; excess=[]
    for pid,n in rows.items():
        if pid not in official: missing.append(pid)
        elif n>int(official[pid][field]): excess.append(pid)
    return {'unknownIDs':missing,'excessPAIDs':excess,'trackedPA':sum(rows.values()),'officialPA':sum(int(s[field]) for s in official.values())}

def counting_policy(group, diff):
    failures=dict(diff)
    warnings=[]
    er=failures.get('earnedRuns')
    if group=='pitching' and er and er['players']>er['teams']:
        warnings.append({'type':'individualTeamEarnedRuns','detail':er})
        del failures['earnedRuns']
    return failures,warnings


def coverage_policy(name,cov,details):
    failures=[]; warnings=[]
    if cov['unknownIDs']: failures.append('unknown player IDs')
    if any(d['difference']>1 for d in details): failures.append('excess PA greater than one')
    if details: warnings.append({'type':'individualPAExcess','details':details})
    minimum=1.0 if name=='woba' else .99
    if not minimum<=cov['coverage']<=1.0: failures.append('league PA coverage outside policy')
    return failures,warnings


def fixtures():
    assert reconcile({1:{'x':2}},{'x':2},['x'])=={}
    assert reconcile({1:{'x':2}},{'x':3},['x'])=={'x':{'players':2,'teams':3}}
    assert coverage({1:2,2:4},{1:{'pa':1}},'pa')['excessPAIDs']==[1]
    assert coverage({2:4},{1:{'pa':1}},'pa')['unknownIDs']==[2]
    def fake(*a,**kw):
        return {'stats':[{'totalSplits':2,'splits':[{'player':{'id':kw['offset']+1},'stat':{'x':1}}]}]}
    assert len(collect(fake,2025,'hitting'))==2
    er={'earnedRuns':{'players':101,'teams':100}}
    assert not counting_policy('pitching',er)[0]
    assert counting_policy('pitching',er)[1]
    assert counting_policy('pitching',{'earnedRuns':{'players':99,'teams':100}})[0]
    assert counting_policy('pitching',dict(er,hits={'players':2,'teams':3}))[0]
    cov={'unknownIDs':[],'coverage':.996}
    assert not coverage_policy('runValue',cov,[{'difference':1}])[0]
    assert coverage_policy('runValue',cov,[{'difference':2}])[0]
    assert coverage_policy('runValue',dict(cov,coverage=.989),[])[0]
    assert coverage_policy('woba',cov,[])[0]
    assert coverage_policy('runValue',dict(cov,unknownIDs=[1]),[])[0]
    assert coverage_policy('runValue',dict(cov,coverage=1.001),[])[0]
    print('PASS final validation policy fixtures')
    print('PASS league validation fixtures')

def main():
    p=argparse.ArgumentParser();p.add_argument('--output',default='advanced-analytics.json');p.add_argument('--self-test',action='store_true');p.add_argument('--constants',default='/tmp/analytics-constants.json');a=p.parse_args();fixtures()
    if a.self_test:return
    c=load('analytics-constants'); player=load('analytics-player-test'); w=load('analytics-woba-test'); rc=load('analytics-rc-test')
    player.self_test();w.fixture();rc.fixtures()
    report={}; issues=[]; warnings=[]; datasets={}
    print("VALIDATION POLICY: 7.5.6f.4",flush=True)
    for y,data in sorted(json.loads(Path(a.constants).read_text())['seasons'].items()):
        year=int(y); mlb=data['MLB']; out={};report[y]=out
        dataset={'hitting':{},'pitching':{}}; datasets[y]=dataset
        for group,fields in [('hitting',c.H),('pitching',c.P)]:
            rows=collect(c.fetch,year,group); diff=reconcile(rows,mlb[group],fields)
            undefined={}; counts={}
            for pid,s in rows.items():
                values=player.hitting(s) if group=='hitting' else player.pitching(s,mlb['fipConstant'])
                dataset[group][pid]=values
                for k,v in values.items():
                    counts[k]=counts.get(k,0)+1
                    if v is None:undefined[k]=undefined.get(k,0)+1
                    elif not math.isfinite(v):raise ValueError(f'Nonfinite {year} {pid} {k}')
            out[group]={'players':len(rows),'differences':diff,'metricCounts':counts,'undefined':undefined}
            print(year,group,json.dumps(out[group]),flush=True)
            failures,notes=counting_policy(group,diff)
            if failures:issues.append(f'{year} {group} totals differ: {failures}')
            warnings.extend(dict(n,year=year,dataset=group) for n in notes)
            if group=='hitting':hit=rows
            elif 'earnedRuns' in diff:
                print('EARNED RUN REVIEW:',year,json.dumps(diff['earnedRuns']),flush=True)
        q=urlencode(dict(type='batter',year=year,position='',team='',min=1,csv='true'))
        wr=w.parse(w.fetch('https://baseballsavant.mlb.com/leaderboard/expected_statistics?'+q),year)
        q=urlencode(dict(year=year,team='',leverage='Neutral',group='Batter',type='All',sub_type='null',min=1,csv='true'))
        rr,excluded=rc.parse(w.fetch('https://baseballsavant.mlb.com/leaderboard/swing-take?'+q),year)
        for name,tracked in [('woba',{pid:r['pa'] for pid,r in wr.items()}),('runValue',{pid:pa for pid,pa,_ in rr})]:
            cov=coverage(tracked,hit,'plateAppearances');cov['leaguePA']=mlb['hitting']['plateAppearances'];cov['coverage']=cov['trackedPA']/cov['leaguePA'];out[name]=cov
            print(year,name,json.dumps(cov),flush=True)
            details=[]
            for pid in cov['excessPAIDs']:
                official=int(hit[pid]['plateAppearances'])
                detail={'playerID':pid,'officialPA':official,'trackedPA':tracked[pid],'difference':tracked[pid]-official}
                try:
                    detail['name']=c.fetch(f'people/{pid}')['people'][0]['fullName']
                except Exception as exc:
                    detail['nameLookupError']=str(exc)
                details.append(detail)
                print('PLAYER PA REVIEW:',year,name,json.dumps(detail),flush=True)
            cov['excessDetails']=details
            failures,notes=coverage_policy(name,cov,details)
            issues.extend(f'{year} {name}: {reason}' for reason in failures)
            warnings.extend(dict(n,year=year,dataset=name) for n in notes)
        out['missingWOBA']=sum(r['woba'] is None for r in wr.values());out['missingXWOBA']=sum(r['est_woba'] is None for r in wr.values())
        out['missingValueDetails']=[{'playerID':pid,'pa':r['pa'],'missingWOBA':r['woba'] is None,'missingXWOBA':r['est_woba'] is None} for pid,r in wr.items() if r['woba'] is None or r['est_woba'] is None]
        for detail in out['missingValueDetails']:
            warnings.append({'type':'missingStatcastValue','year':year,'detail':detail})
            print('MISSING STATCAST VALUE:',year,json.dumps(detail),flush=True)
        result=rc.calculate(rr,mlb['runsPerPA']);mean=sum(n*v for _,n,v in result)/sum(n for _,n,v in result)
        if not math.isclose(mean,100,rel_tol=0,abs_tol=1e-9):raise ValueError('RC normalisation failed')
        for pid, rec in wr.items():
            if pid not in dataset['hitting']: continue
            dataset['hitting'][pid].update(wOBA=rec['woba'], xwOBA=rec['est_woba'], wobaPA=rec['pa'])
        for pid, pa, rv in rr:
            if pid not in dataset['hitting']: continue
            dataset['hitting'][pid].update(battingRunValue=rv, runValuePA=pa)
        out['rcMean']=mean;print(year,'RC weighted mean',mean,'missing wOBA/xwOBA',out['missingWOBA'],out['missingXWOBA'],flush=True)
    if not report:raise ValueError('No seasons')
    Path('league-validation.json').write_text(json.dumps({'seasons':report,'reviewIssues':issues,'warnings':warnings,'policyVersion':'7.5.6f.4'},indent=2,allow_nan=False))
    print('VALIDATION WARNINGS:',json.dumps(warnings),flush=True)
    print('REVIEW ISSUES:',issues,flush=True)
    if issues:raise SystemExit('REVIEW REQUIRED — reconciliation or coverage differences')
    from datetime import datetime, timezone
    import os, tempfile
    target=Path(a.output); target.parent.mkdir(parents=True,exist_ok=True)
    payload={'schema':1,'generatedAt':datetime.now(timezone.utc).isoformat(),'seasons':datasets,'warnings':warnings,'policyVersion':'7.5.6f.4','sources':{'ISO':'MLB Stats API','BABIP':'MLB Stats API','FIP':'MLB Stats API','wOBA':'Baseball Savant','xwOBA':'Baseball Savant','battingRunValue':'Baseball Savant context-neutral'}}
    with tempfile.NamedTemporaryFile(mode='w',dir=target.parent,delete=False) as f:
        tmp=Path(f.name)
        try:
            json.dump(payload,f,allow_nan=False); f.flush(); os.fsync(f.fileno())
        except Exception:
            tmp.unlink(); raise
    os.replace(tmp,target)
    print('PASS PRODUCTION ANALYTICS:',len(datasets),'seasons;',target)
if __name__=='__main__':main()
