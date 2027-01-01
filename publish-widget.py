"""Publish a small data file for the iPhone widgets.

The main feed is several megabytes, too large for a widget to load safely.
This takes the most likely lineups and the next week of rated games from the
same validated feed, so the widgets always agree with the app.
"""
import base64
from datetime import datetime, timedelta, timezone
import json
import math
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent
TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
POSITIONS = ("C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "DH")
APPLE_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)
# Keep in step with BCWatch.reasons in the app.
REASONS = (("Playoff implications", 65, "Big game in the playoff race"), ("Divisional importance", 100, "Division rivals"),
           ("Team quality", 54, "Two winning teams"), ("Starting pitcher matchup", 70, "Two strong starting pitchers"),
           ("Star availability", 77, "Star hitters on show"), ("Recent form", 60, "Teams in good form"),
           ("Competitiveness", 85, "Evenly matched"))


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def when(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def build(feed, now):
    def part(name):
        return json.loads(base64.b64decode(feed["files"][name], validate=True))
    likely, watch = part("likely-lineup"), part("watch")
    lineups = {}
    for team in likely["teams"]:
        names = {s["position"]: (s.get("starter") or {}).get("name") for s in team["slots"]}
        require(set(names) <= set(POSITIONS), "Unexpected position")
        lineups[str(team["team"])] = [{"position": p, "name": names.get(p)} for p in POSITIONS]
    require({int(t) for t in lineups} == TEAMS, "Incomplete lineups")
    upcoming = sorted((g for g in watch["games"] if when(g["game"]["gameDate"]) > now), key=lambda g: g["game"]["gameDate"])
    games = []
    for row in upcoming:
        game, score = row["game"], row.get("score")
        if when(game["gameDate"]) - when(upcoming[0]["game"]["gameDate"]) > timedelta(days=8):
            break
        if score is None:
            continue
        require(math.isfinite(score) and 0 <= score <= 100, "Invalid rating")
        values = {f["name"]: f.get("value") or 0 for f in row.get("factors") or []}
        away, home = (game["teams"][side]["team"]["id"] for side in ("away", "home"))
        require({away, home} <= TEAMS, "Unexpected team")
        games.append({"id": game["gamePk"], "date": game["gameDate"], "away": away, "home": home, "score": round(score, 1),
                      "reasons": [text for name, least, text in REASONS if values.get(name, 0) >= least][:2]})
    return {"schema": 1, "generated": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "lineupsUpdated": (APPLE_EPOCH + timedelta(seconds=likely["updated"])).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "opener": upcoming[0]["game"]["gameDate"] if upcoming else None, "lineups": lineups, "games": games}


def main(source, target):
    data = build(json.loads(source.read_bytes()), datetime.now(timezone.utc))
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False), encoding="utf-8")
    print(f"WIDGET DATA PUBLISHED: 30 lineups, {len(data['games'])} rated games, {target.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main(Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "Published/feed.json",
         Path(sys.argv[2]) if len(sys.argv) > 2 else ROOT / "site/widget.json")
