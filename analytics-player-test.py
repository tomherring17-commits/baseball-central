import argparse, json, math, importlib.util
from pathlib import Path

spec = importlib.util.spec_from_file_location('constants', Path(__file__).with_name('analytics-constants.py'))
constants = importlib.util.module_from_spec(spec)
spec.loader.exec_module(constants)

def count(s, key):
    v = int(s[key])
    if v < 0: raise ValueError('Negative '+key)
    return v

def hitting(s):
    ab,h,tb,hr,k,sf = [count(s,f) for f in ('atBats','hits','totalBases','homeRuns','strikeOuts','sacFlies')]
    d=ab-k-hr+sf
    if not 0 <= hr <= h <= ab or tb < h or d < h-hr: raise ValueError('Invalid hitting totals')
    return {'ISO': (tb-h)/ab if ab else None, 'BABIP': (h-hr)/d if d else None}

def pitching(s,c):
    outs,hr,bb,hbp,k = [count(s,f) for f in ('outs','homeRuns','baseOnBalls','hitByPitch','strikeOuts')]
    return {'FIP': (13*hr+3*(bb+hbp)-2*k)*3/outs+c if outs else None}

def self_test():
    h=hitting(dict(atBats=100,hits=30,totalBases=50,homeRuns=5,strikeOuts=20,sacFlies=5))
    assert math.isclose(h['ISO'],.2) and math.isclose(h['BABIP'],25/80)
    assert math.isclose(pitching(dict(outs=19,homeRuns=1,baseOnBalls=2,hitByPitch=1,strikeOuts=5),3.1)['FIP'],12*3/19+3.1)
    assert pitching(dict(outs=0,homeRuns=0,baseOnBalls=0,hitByPitch=0,strikeOuts=0),3.1)['FIP'] is None
    assert hitting(dict(atBats=0,hits=0,totalBases=0,homeRuns=0,strikeOuts=0,sacFlies=0))['ISO'] is None
    print('PASS calculation fixtures')

def main():
    p=argparse.ArgumentParser(); p.add_argument('--constants',required=True); args=p.parse_args()
    self_test()
    seasons=json.loads(Path(args.constants).read_text())['seasons']
    for year, data in sorted(seasons.items()):
        for group in ('hitting','pitching'):
            offset=0; seen=set(); valid=0; unavailable=0; examples=[]
            while True:
                response=constants.fetch('stats',stats='season',group=group,season=year,sportIds=1,gameType='R',playerPool='ALL',limit=500,offset=offset)
                blocks=response['stats']
                if len(blocks)!=1: raise ValueError('Unexpected stats blocks')
                block=blocks[0]; rows=block['splits']; total=int(block['totalSplits'])
                if not rows: raise ValueError('Empty page before completion')
                for row in rows:
                    pid=row['player']['id']
                    if pid in seen: raise ValueError(f'Duplicate player {pid}; check aggregate rows/pagination')
                    seen.add(pid)
                    s=row['stat']; result=hitting(s) if group=='hitting' else pitching(s,data['MLB']['fipConstant'])
                    if all(v is not None for v in result.values()): valid+=1
                    else: unavailable+=1
                    if len(examples)<3 and all(v is not None for v in result.values()): examples.append((row['player'].get('fullName',pid),result))
                offset+=len(rows)
                if offset==total: break
                if offset>total: raise ValueError('Pagination exceeds total')
            if valid==0: raise ValueError('No valid player calculations')
            print(f'PASS {year} {group}: {len(seen)} players; {valid} complete; {unavailable} undefined')
            for name,result in examples: print(name, result)
    print('PASS PLAYER ANALYTICS INPUTS AND CALCULATIONS')

if __name__=='__main__': main()
