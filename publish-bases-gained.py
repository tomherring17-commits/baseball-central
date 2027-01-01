"""Phase 7.6.1: validated Baseball Central Bases Gained analytics.

Batting   Bases Gained  = total bases + walks + hit by pitch + stolen bases - caught stealing
Pitching  Bases Allowed = the same five events, charged to the pitcher

Rates are per plate appearance / batter faced. Indices compare a player's rate
with the MLB rate for that season (100 = average). The batting index rises with
more bases gained; the pitching index rises with fewer bases allowed, so above
100 is always better. Percentiles use players with at least QUALIFIER PA/BF.

Not park-adjusted, and NOT Baseball Savant's "Net Bases Gained", which measures
base-stealing only. Publishes whole verified seasons or nothing.
"""
import argparse
import copy
from datetime import datetime, timedelta, timezone
import importlib.util
import json
import math
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent
POLICY = "7.6.1"
SOURCE = "MLB Stats API, regular season"
UTC = timezone.utc
LATEST_TTL = timedelta(hours=24)
HISTORICAL_TTL = timedelta(days=30)
QUALIFIER = 100
EVENTS = ("totalBases", "baseOnBalls", "hitByPitch", "stolenBases", "caughtStealing")
# Player and team records must agree exactly on these.
EXACT = ("totalBases", "baseOnBalls", "hitByPitch")
# Running events occasionally differ slightly between individual and team
# records. Accept up to 1%, and always record the difference as a warning.
RUNNING = ("stolenBases", "caughtStealing")
RUNNING_TOLERANCE = .01
EXPOSURE = {"hitting": "plateAppearances", "pitching": "battersFaced"}
TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
ERRORS = (OSError, ValueError, KeyError, TypeError, ArithmeticError, subprocess.SubprocessError)


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def now():
    return datetime.now(UTC).isoformat()


def stamp(value):
    parsed = datetime.fromisoformat(value)
    require(parsed.tzinfo is not None and parsed <= datetime.now(UTC), "Invalid timestamp")
    return parsed


def count(value):
    if isinstance(value, str) and value.isdecimal():
        value = int(value)
    require(type(value) is int and value >= 0, f"Invalid count: {value!r}")
    return value


def bases(row):
    return sum(row[f] for f in EVENTS[:4]) - row["caughtStealing"]


def totals(rows, field):
    return {f: sum(r[f] for r in rows) for f in (field, *EVENTS)}


def calculate_group(group, source, team_rows):
    """Recomputes every published value from the raw event counts."""
    field = EXPOSURE[group]
    players = {}
    for pid, stats in source.items():
        require(int(pid) > 0, "Invalid player ID")
        players[str(int(pid))] = {f: count(stats[f]) for f in (field, *EVENTS)}
    require(len(players) == len(source), "Duplicate player ID")
    league = totals([{f: count(r[f]) for f in (field, *EVENTS)} for r in team_rows], field)
    summed = totals(players.values(), field)
    warnings = []
    for f in (field, *EXACT):
        require(summed[f] == league[f], f"{group} {f}: players {summed[f]} != teams {league[f]}")
    for f in RUNNING:
        difference = abs(summed[f] - league[f])
        if difference:
            require(difference <= RUNNING_TOLERANCE * league[f], f"{group} {f}: difference outside policy")
            warnings.append({"group": group, "field": f, "players": summed[f], "teams": league[f]})
    # Baseline is every base by every player, including pinch-runners who never
    # batted (their bases count for the league; they have no individual rate).
    return finish_group(group, players, summed), warnings


def finish_group(group, players, summed):
    field = EXPOSURE[group]
    require(summed[field] > 0 and bases(summed) > 0, "No playing time")
    average = bases(summed) / summed[field]
    rows = {}
    for pid, p in players.items():
        n, total = p[field], bases(p)
        rate = total / n if n else None
        # Batting: percentage above/below average. Pitching: mirrored around
        # 100 so that fewer bases allowed scores higher.
        relative = 100 * rate / average if n else None
        index = relative if group == "hitting" or relative is None else 200 - relative
        rows[pid] = {**p, "bases": total, "rate": rate, "index": index, "percentile": None}
    qualified = sorted(r["index"] for r in rows.values() if r[field] >= QUALIFIER)
    for r in rows.values():
        if r[field] >= QUALIFIER:
            below = sum(v < r["index"] for v in qualified)
            tied = sum(v == r["index"] for v in qualified)
            r["percentile"] = round(100 * (below + tied / 2) / len(qualified))
    return {"league": {**summed, "bases": bases(summed), "rate": average, "qualified": len(qualified)},
            "players": rows}


def assemble(year, groups, teams):
    result = {"season": year, "generatedAt": now(), "qualifier": QUALIFIER, "warnings": []}
    for group in EXPOSURE:
        result[group], notes = calculate_group(group, groups[group], teams[group])
        result["warnings"] += notes
    return validate_season(result, year)


def validate_season(season, year):
    require(season["season"] == year and 2024 <= year <= datetime.now(UTC).year
            and season["qualifier"] == QUALIFIER, "Season identity mismatch")
    stamp(season["generatedAt"])
    for group, field in EXPOSURE.items():
        data = season[group]
        require(data["players"], "No players")
        raw = {pid: {f: count(r[f]) for f in (field, *EVENTS)} for pid, r in data["players"].items()}
        require(all(str(int(pid)) == pid and int(pid) > 0 for pid in raw), "Invalid player ID")
        expected = finish_group(group, raw, totals(raw.values(), field))
        require(data["league"].keys() == expected["league"].keys(), "Unexpected league fields")
        pairs = [(data["league"], expected["league"])]
        pairs += [(data["players"][pid], row) for pid, row in expected["players"].items()]
        for actual, row in pairs:
            require(actual.keys() == row.keys(), "Unexpected fields")
            for key, value in row.items():
                ok = actual[key] is None if value is None else (
                    type(actual[key]) in (int, float)
                    and math.isclose(actual[key], value, rel_tol=1e-9, abs_tol=1e-9))
                require(ok, f"{group} {key}: incorrect value")
    require(season["hitting"]["league"]["plateAppearances"] == season["pitching"]["league"]["battersFaced"],
            "Batting PA and pitching BF disagree")
    return season


def validate_feed(feed):
    require(feed["schema"] == 1 and feed["policyVersion"] == POLICY and feed["source"] == SOURCE,
            "Unexpected schema or policy")
    generated = stamp(feed["generatedAt"])
    require(isinstance(feed["seasons"], dict) and feed["seasons"], "No seasons")
    for year, season in feed["seasons"].items():
        require(str(int(year)) == year, "Invalid season key")
        validate_season(season, int(year))
        require(stamp(season["generatedAt"]) <= generated, "Invalid season generation")
    return feed


def read_feed(path):
    return validate_feed(json.loads(Path(path).read_bytes()))


def live_season(year):
    """Returns None only when the season has no playing time yet."""
    api, publisher = load("analytics-constants"), load("publish-analytics")
    teams = {}
    for group in EXPOSURE:
        response = api.fetch("teams/stats", stats="season", group=group, season=year, sportIds=1, gameType="R")
        splits = [row for block in response["stats"] for row in block["splits"]]
        if not splits:
            return None
        require(len(splits) == 30 and {int(r["team"]["id"]) for r in splits} == TEAMS,
                f"Incomplete {group} team totals")
        teams[group] = [r["stat"] for r in splits]
    if not any(count(r["plateAppearances"]) for r in teams["hitting"]):
        return None
    return assemble(year, {g: publisher.collect(api.fetch, year, g) for g in EXPOSURE}, teams)


def season_years(today=None):
    """MLB regular seasons never start before March, so January and February
    must not depend on the API already knowing about the new season."""
    today = today or datetime.now(UTC)
    return list(range(2024, today.year + (today.month >= 3)))


def refresh(output, previous, mode, force=False, build=live_season, years=None):
    old = None
    if previous and previous.is_file():
        try:
            old = read_feed(previous)
        except ERRORS as exc:
            print(f"::warning::Invalid previous Bases Gained feed; rebuilding every season: {exc}", flush=True)
    if old and mode in ("lockout", "unknown"):
        print(f"BASES GAINED CACHE HIT: {mode}", flush=True)
        return write(output, old)
    seasons = dict(old["seasons"]) if old else {}
    fresh = []
    try:
        candidates = years or season_years()
        for year in candidates:
            prior = seasons.get(str(year))
            ttl = LATEST_TTL if year == max(candidates) else HISTORICAL_TTL
            if prior and not force and mode != "recovery" and datetime.now(UTC) - stamp(prior["generatedAt"]) < ttl:
                continue
            season = build(year)
            if season is None:
                require(year == datetime.now(UTC).year and not prior, f"{year}: season unexpectedly empty")
                print(f"NO PLAYING TIME YET: {year}", flush=True)
                continue
            seasons[str(year)] = validate_season(season, year)
            fresh.append(year)
            print(f"BASES GAINED VERIFIED: {year}; {len(season['hitting']['players'])} hitters, "
                  f"{len(season['pitching']['players'])} pitchers; warnings={season['warnings']}", flush=True)
        require(seasons, "No verified seasons")
    except ERRORS as exc:
        if old is None:
            raise
        print(f"::warning::Bases Gained refresh failed; keeping last verified dataset: {exc}", flush=True)
        return write(output, old)
    if old and not fresh:
        print("BASES GAINED CACHE HIT: all seasons current", flush=True)
        return write(output, old)
    print(f"PASS BASES GAINED: {len(seasons)} seasons; fresh={fresh}", flush=True)
    return write(output, {"schema": 1, "policyVersion": POLICY, "generatedAt": now(),
                          "source": SOURCE, "seasons": seasons})


def write(path, feed):
    validate_feed(feed)
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as f:
        json.dump(feed, f, allow_nan=False, separators=(",", ":"))
    Path(f.name).replace(path)
    path.chmod(0o644)
    return feed


def self_test():
    def row(field, n, tb, bb, hbp, sb, cs):
        return {field: n, "totalBases": tb, "baseOnBalls": bb, "hitByPitch": hbp,
                "stolenBases": sb, "caughtStealing": cs}

    def rejects(fn):
        try:
            fn()
        except (ValueError, KeyError):
            return
        raise AssertionError("Invalid input accepted")

    def fixture(year):
        out = {}
        for group, field in EXPOSURE.items():
            out[group] = {1: row(field, 200, 100, 20, 2, 10, 2), 2: row(field, 200, 60, 10, 0, 1, 1),
                          3: row(field, 50, 10, 2, 0, 0, 0), 4: row(field, 0, 0, 0, 0, 1, 0)}
        teams = {g: [totals(list(rows.values()), EXPOSURE[g])] for g, rows in out.items()}
        return assemble(year, out, teams)

    s = fixture(2024)
    a, b, c, d = (s["hitting"]["players"][k] for k in "1234")
    assert a["bases"] == 130 and a["rate"] == .65 and b["bases"] == 70 and d["bases"] == 1
    assert d["rate"] is None and d["index"] is None
    league = (130 + 70 + 12 + 1) / 450
    assert math.isclose(a["index"], 100 * .65 / league)
    assert (a["percentile"], b["percentile"], c["percentile"]) == (75, 25, None)
    p = s["pitching"]["players"]
    assert p["1"]["index"] < 100 < p["2"]["index"] and p["1"]["percentile"] == 25
    print("PASS Bases Gained calculation fixtures")

    one = {1: row("plateAppearances", 100, 40, 10, 1, 200, 50)}
    near, far = (dict(one[1], stolenBases=n) for n in (201, 210))
    assert calculate_group("hitting", one, [near])[1][0]["field"] == "stolenBases"
    rejects(lambda: calculate_group("hitting", one, [far]))
    rejects(lambda: calculate_group("hitting", one, [dict(one[1], totalBases=41)]))
    rejects(lambda: calculate_group("hitting", {1: {"plateAppearances": 1}}, [one[1]]))
    for change in (lambda x: x["hitting"]["players"]["1"].update(index=200),
                   lambda x: x["hitting"]["players"]["1"].update(totalBases=101),
                   lambda x: x["pitching"]["players"].pop("2"),
                   lambda x: x["pitching"]["players"]["1"].update(percentile=99)):
        bad = copy.deepcopy(s)
        change(bad)
        rejects(lambda: validate_season(bad, 2024))
    rejects(lambda: validate_season(s, 2025))
    print("PASS reconciliation and corruption fixtures")

    assert season_years(datetime(2027, 1, 1, tzinfo=UTC)) == [2024, 2025, 2026]
    assert season_years(datetime(2027, 3, 1, tzinfo=UTC)) == [2024, 2025, 2026, 2027]

    def unused(year):
        raise AssertionError("Unexpected network use")

    def outage(year):
        raise ValueError("simulated outage")

    with tempfile.TemporaryDirectory() as temp:
        path, other = Path(temp) / "a.json", Path(temp) / "b.json"
        # The first dataset must be obtainable during a lockout.
        refresh(path, None, "lockout", build=fixture, years=[2024, 2025])
        original = path.read_bytes()
        for mode in ("lockout", "unknown", "normal"):
            refresh(other, path, mode, build=unused, years=[2024, 2025])
            assert other.read_bytes() == original
        refresh(path, path, "recovery", build=lambda y: fixture(y) if y == 2024 else outage(y), years=[2024, 2025])
        refresh(path, path, "normal", force=True, build=lambda y: None, years=[2024, 2025])
        assert path.read_bytes() == original
        rejects(lambda: refresh(Path(temp) / "none.json", None, "normal", build=outage, years=[2024]))
        assert not (Path(temp) / "none.json").exists()
        path.write_text("{broken")
        assert set(refresh(path, path, "lockout", build=fixture, years=[2024, 2025])["seasons"]) == {"2024", "2025"}
    print("PASS lockout bootstrap, cache, outage and recovery fixtures")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--verify-only", type=Path)
    parser.add_argument("--output", type=Path, default=Path("bases-gained.json"))
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--mode", choices=("normal", "lockout", "unknown", "recovery"), default="unknown")
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
    elif args.verify_only:
        print("PASS BASES GAINED FEED:", ", ".join(sorted(read_feed(args.verify_only)["seasons"])))
    else:
        refresh(args.output.resolve(), args.previous and args.previous.resolve(), args.mode, args.force)


if __name__ == "__main__":
    main()
