"""Copy verified season analytics from the analytics-data branch into the site.

Called by publish.yml. Each dataset is validated independently, so a problem
with one never blocks the other or the main Baseball Central feed.
"""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
REF = "refs/baseball-central/analytics-data"
DATASETS = {"park-adjusted-analytics.json": "publish-park-analytics",
            "bases-gained.json": "publish-bases-gained"}


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main(site):
    fetched = subprocess.run(["git", "fetch", "--depth=1", "origin", f"+refs/heads/analytics-data:{REF}"],
                             capture_output=True, text=True)
    if fetched.returncode:
        print("::warning::No season analytics yet. Run the Refresh Season Analytics workflow. "
              + fetched.stderr.strip().replace("\n", " "))
        return 0
    failures = 0
    for name, publisher in DATASETS.items():
        try:
            blob = subprocess.run(["git", "show", f"{REF}:{name}"], check=True, capture_output=True).stdout
            with tempfile.TemporaryDirectory() as temp:
                candidate = Path(temp) / name
                candidate.write_bytes(blob)
                feed = load(publisher).read_feed(candidate)
            site.mkdir(parents=True, exist_ok=True)
            (site / name).write_bytes(blob)
            print(f"SEASON ANALYTICS PUBLISHED: {name}; seasons {', '.join(sorted(feed['seasons']))}; "
                  f"generated {feed['generatedAt']}")
        except (OSError, ValueError, KeyError, TypeError, ArithmeticError, subprocess.SubprocessError) as exc:
            failures += 1
            print(f"::warning::SEASON ANALYTICS UNAVAILABLE: {name}: {exc}")
    return 1 if failures == len(DATASETS) else 0


if __name__ == "__main__":
    sys.exit(main(Path("site")))
