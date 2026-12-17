import datetime as dt
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

UTC = dt.timezone.utc
TTL = dt.timedelta(hours=24)


def read(path):
    data = json.loads(path.read_text(), parse_constant=lambda x: (_ for _ in ()).throw(ValueError(x)))
    if data['schema'] != 1 or data['policyVersion'] != '7.5.6f.4':
        raise ValueError('Unexpected analytics schema or policy')
    stamp = dt.datetime.fromisoformat(data['generatedAt'])
    if stamp.tzinfo is None or stamp > dt.datetime.now(UTC):
        raise ValueError('Invalid generation timestamp')
    years = data['seasons']
    if not years or any(not y.isdigit() or not all(isinstance(v.get(g), dict) and v[g] for g in ('hitting', 'pitching')) for y, v in years.items()):
        raise ValueError('Incomplete analytics seasons')
    return data, stamp


def atomic_copy(src, dst):
    dst.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=dst.parent, delete=False) as f:
        tmp = Path(f.name)
    try:
        shutil.copyfile(src, tmp)
        os.replace(tmp, dst)
    finally:
        tmp.unlink(missing_ok=True)


def main():
    backup = Path(os.environ['RUNNER_TEMP']) / 'baseball-backup' / 'advanced-analytics.json'
    site = Path('site/advanced-analytics.json')
    old = None
    if backup.exists():
        try:
            old = read(backup)
        except (ValueError, KeyError, TypeError, OSError) as exc:
            print('::warning::Invalid analytics backup: ' + str(exc))
    mode = os.environ.get('BC_LABOUR_MODE', 'unknown')
    if old and (mode in ('lockout', 'unknown') or (mode != 'recovery' and dt.datetime.now(UTC) - old[1] < TTL)):
        atomic_copy(backup, site)
        print('ANALYTICS CACHE HIT:', mode, old[0]['generatedAt'])
        return
    try:
        with tempfile.TemporaryDirectory() as d:
            constants = Path(d) / 'constants.json'
            output = Path(d) / 'analytics.json'
            subprocess.run(['python3', '-u', 'analytics-constants.py', '--output', str(constants)], check=True, timeout=120)
            subprocess.run(['python3', '-u', 'publish-analytics.py', '--constants', str(constants), '--output', str(output)], check=True, timeout=900)
            new, _ = read(output)
            if old and not set(old[0]['seasons']) <= set(new['seasons']):
                raise ValueError('Historical season disappeared')
            atomic_copy(output, site)
            atomic_copy(output, backup)
            print('ANALYTICS FRESH:', len(new['seasons']), 'seasons')
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        print('::warning::Analytics refresh failed: ' + str(exc))
        if old:
            atomic_copy(backup, site)
            print('ANALYTICS FALLBACK: last verified dataset')
        else:
            print('::warning::No verified analytics dataset available')


if __name__ == '__main__':
    main()
