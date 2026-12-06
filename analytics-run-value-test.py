import csv, io, json, math, importlib.util
from pathlib import Path
spec=importlib.util.spec_from_file_location('woba',Path(__file__).with_name('analytics-woba-test.py'))

def inspect(raw):
    reader=csv.DictReader(io.StringIO(raw))
    fields=reader.fieldnames or []
    if 'player_id' not in fields: raise ValueError(f'Unexpected CSV header: {fields}')
    rows=list(reader)
    if not rows: raise ValueError('Empty leaderboard')
    ids=[int(r['player_id']) for r in rows]
    if len(set(ids))!=len(ids): raise ValueError('Duplicate players')
    return fields,rows

def main():
    assert len(inspect('player_id,pa,run_value\n1,20,2\n')[1])==1
    try: inspect('player_id,pa\n1,2\n1,3\n')
    except ValueError: pass
    else: raise AssertionError('Duplicate accepted')
    print('PASS CSV discovery fixtures')
    import sys
    if '--self-test' in sys.argv: return
    mod=importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    for year in (2024,2025,2026):
        url = f"https://baseballsavant.mlb.com/leaderboard/swing-take?year={year}&team=&leverage=Neutral&group=Batter&type=All&sub_type=null&min=1&csv=true"      
        fields,rows=inspect(mod.fetch(url))
        print(f'SEASON {year}: {len(rows)} players; COLUMNS: {fields}',flush=True)
        for pid in ('592450','665742','660271'):
            print('SAMPLE',year,pid,next((r for r in rows if r['player_id']==pid),None))
        for field in fields:
            if 'run' not in field.lower() and field.lower() not in ('pa','pitches'): continue
            values=[]
            for r in rows:
                try:
                    v=float(r[field]); assert math.isfinite(v); values.append(v)
                except (ValueError,TypeError,AssertionError): pass
            print('FIELD',field,'numeric',len(values),'sum',round(sum(values),4))
    print('PASS RUN VALUE DISCOVERY — definition and coverage review required')

if __name__=='__main__': main()
