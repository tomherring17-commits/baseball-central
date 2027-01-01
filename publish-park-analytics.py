"""Phase 7.5.6k.1: validated, independently refreshable BC park analytics.

Run in a staging directory; never writes the existing advanced analytics feed.
Only publish a whole verified season, and retain the last verified dataset on
failed refreshes. Run by refresh-season-analytics.yml; the verified result is
published by publish.yml.
"""
import argparse
from collections import Counter
from datetime import datetime, timedelta, timezone
import importlib.util
import math
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
POLICY = "7.5.6k.1"
POLICIES = {"exposure": "7.5.6i.2", "hitting": "7.5.6j.2.1", "pitching": "7.5.6j.1"}
SOURCES = {
    "official": "MLB Stats API, regular season",
    "park": "Baseball Savant actual venue PA/BF-weighted run factors",
    "battingRunValue": "Baseball Savant context-neutral batting run value",
    "BCRCPlus": "BC park-adjusted run-value estimate; not FanGraphs wRC+",
    "BCERAPlus": "BC park-adjusted ERA estimate; not vendor ERA+",
    "BCFIPMinus": "BC park-adjusted FIP estimate; not vendor FIP-",
}
UTC = timezone.utc
LATEST_TTL = timedelta(hours=24)
HISTORICAL_TTL = timedelta(days=30)


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


P = load("analytics-park-pitching")
H = load("analytics-park-hitting")
E = load("analytics-league-exposure")
C = load("analytics-constants")


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def stamp(value):
    parsed = datetime.fromisoformat(value)
    require(parsed.tzinfo is not None and parsed <= datetime.now(UTC), "Invalid timestamp")
    return parsed


def now():
    return datetime.now(UTC).isoformat()


def equal_number(actual, expected):
    if expected is None:
        return actual is None
    return type(actual) in (int, float) and math.isfinite(actual) and math.isclose(
        actual, expected, rel_tol=1e-12, abs_tol=1e-9)


def same(actual, expected, label):
    require(equal_number(actual, expected), f"{label}: incorrect numeric value")


def report_header(report, year, group, exposure_stamp):
    require(report["schema"] == 1 and report["policyVersion"] == POLICIES[group]
            and type(report["season"]) is int and report["season"] == year
            and report["diagnosticOnly"] is True, f"Invalid {group} report")
    require(report["exposureGeneratedAt"] == exposure_stamp, "Reports use different exposure generations")
    require(stamp(report["generatedAt"]) >= stamp(exposure_stamp), "Regressive report timestamp")


def park_record(row, n, source=None):
    missing, status, factor = row["missingExposure"], row["parkStatus"], row["runParkIndex"]
    if not n:
        require(missing is None and status == "noExposure" and factor is None,
                "Invalid zero exposure")
    else:
        missing = P.count(missing)
        require(missing <= n, "Missing exposure exceeds official count")
        expected = "complete" if not missing else "estimated" if missing * 100 <= 2 * n else "unavailable"
        require(status == expected, "Invalid park status")
        if status == "unavailable":
            require(factor is None, "Unsafe park factor")
        else:
            require(0 < P.finite(factor) < 300, "Invalid park factor")
    if source is not None:
        require(n == source["expectedExposure"] and missing == source["missingExposure"]
                and status == source["status"], "Player exposure mismatch")
        same(factor, source["runIndex"], "Player park factor")
    return {"expectedExposure": n, "status": status, "runIndex": factor,
            "missingExposure": missing, "missingVenues": {}}


def validate_hitting(report, exposure=None):
    require(report["coverageGatePassed"] is True and report["validationStatus"] == "passed",
            "Batting league coverage gate not passed")
    require(report["teamTotals"] == report["playerTotals"], "Hitting totals disagree")
    players = report["players"]
    require(isinstance(players, dict) and players, "No hitting records")
    official, tracked, park_rows = {}, [], {}
    for pid, row in players.items():
        require(str(P.positive(pid)) == pid, "Invalid hitting player ID")
        n = P.count(row["plateAppearances"])
        official[pid] = {"plateAppearances": n}
        if n:
            source = exposure["players"][pid] if exposure is not None else None
            park_rows[pid] = park_record(row, n, source)
        else:
            park_record(row, n)
        if row["runValuePA"] is None:
            require(row["battingRunValue"] is None, "Untracked run value")
        else:
            tracked.append((pid, P.positive(row["runValuePA"]), P.finite(row["battingRunValue"])))
    if exposure is None:
        exposure = {"officialPlayers": len(players), "officialTeamTotal": report["teamTotals"]["plateAppearances"],
                    "players": park_rows}
    # Replay the existing approved calculation from the preserved source values.
    expected = H.calculate_players(official, report["teamTotals"], exposure, tracked)
    # Summation order can differ after JSON serialisation; compare numeric values with tolerance.
    for key in ("coverage", "baseline", "normalisation"):
        require(set(report[key]) == set(expected[key]), f"Unexpected {key} fields")
        for field, value in expected[key].items():
            same(report[key][field], value, key + "." + field)
    for key in ("metricCounts", "statusCounts", "unavailableReasons", "runValueQualityCounts"):
        require(report[key] == expected[key], f"Inconsistent hitting {key}")
    require(report["metricCounts"]["BCRCPlus"] > 0, "No verified BC RC+")
    require(sorted(report["warnings"], key=lambda w: w["playerID"]) ==
            sorted(expected["warnings"], key=lambda w: w["playerID"]), "Unaccounted hitting warning")
    for pid, row in expected["players"].items():
        actual = players[pid]
        require(not any(k.startswith("candidate") for k in actual), "Diagnostic candidate leaked")
        for field, value in row.items():
            if type(value) in (int, float) or value is None:
                if value is None:
                    require(actual[field] is None, f"{pid} {field}: expected null")
                else:
                    same(actual[field], value, f"{pid} {field}")
            else:
                require(actual[field] == value, f"{pid} {field}: mismatch")


def validate_pitching(report, exposure=None):
    baseline = P.league_baseline(report["teamTotals"])
    require(set(report["baseline"]) == set(baseline), "Unexpected pitching baseline")
    for field, value in baseline.items():
        same(report["baseline"][field], value, field)
    diffs = {f: {"players": P.count(report["playerTotals"][f]), "teams": P.count(report["teamTotals"][f])}
             for f in P.PITCH_FIELDS if report["playerTotals"][f] != report["teamTotals"][f]}
    for f, d in diffs.items():
        require(f == "earnedRuns" and d["players"] > d["teams"], "Pitching totals disagree")
    expected_warnings = [{"type": "individualTeamEarnedRuns", "detail": d} for d in diffs.values()]
    require(report["warnings"] == expected_warnings, "Unaccounted pitching warning")
    players = report["players"]
    require(isinstance(players, dict) and players, "No pitching records")
    counts, reasons, positive_ids = Counter(), Counter(), set()
    total_outs = total_bf = 0
    for pid, row in players.items():
        require(str(P.positive(pid)) == pid, "Invalid pitching player ID")
        outs, bf = P.count(row["outs"]), P.count(row["battersFaced"])
        total_outs += outs
        total_bf += bf
        if bf:
            positive_ids.add(pid)
        source = exposure["players"][pid] if bf and exposure is not None else None
        park_record(row, bf, source)
        era, fip = row["ERA"], row["FIP"]
        if not outs:
            require(era is None and fip is None, "Rates for zero innings")
        else:
            require(P.finite(era) >= 0, "Invalid ERA")
            P.finite(fip)
        park = row["runParkIndex"]
        plus, minus = P.indices(era, fip, baseline, park)
        r1 = "noInnings" if era is None else "noParkFactor" if park is None else "zeroERA" if era == 0 else None
        r2 = "noInnings" if fip is None else "noParkFactor" if park is None else None
        for field, value, reason, reason_field in (
            ("BCERAPlus", plus, r1, "ERAPlusUnavailableReason"),
            ("BCFIPMinus", minus, r2, "FIPMinusUnavailableReason"),
        ):
            same(row[field], value, pid + " " + field)
            require(row[reason_field] == reason, "Incorrect pitching unavailable reason")
            if value is None:
                reasons[f"{field}:{reason}"] += 1
            else:
                counts[field] += 1
    require(total_outs == report["playerTotals"]["outs"] and total_bf == report["playerTotals"]["battersFaced"],
            "Pitching exposure totals mismatch")
    require(dict(counts) == report["metricCounts"] and dict(reasons) == report["unavailableReasons"],
            "Incorrect pitching metric counts")
    require(all(counts[k] > 0 for k in ("BCERAPlus", "BCFIPMinus")), "No verified pitching indices")
    if exposure is not None:
        require(positive_ids == set(exposure["players"]) and len(players) == exposure["officialPlayers"]
                and total_bf == exposure["officialTeamTotal"], "Pitching exposure changed")


H_KEYS = ("teamTotals", "playerTotals", "coverage", "baseline", "normalisation",
          "metricCounts", "statusCounts", "unavailableReasons", "runValueQualityCounts",
          "warnings", "coverageGatePassed", "validationStatus")
P_KEYS = ("teamTotals", "playerTotals", "baseline", "metricCounts", "unavailableReasons", "warnings")
H_ROW = ("plateAppearances", "runValuePA", "battingRunValue", "runValueStatus", "runValueQuality",
         "runValueCoverage", "runValuePADifference", "runParkIndex", "parkStatus", "missingExposure",
         "unadjustedRCIndex", "BCRCPlus", "BCRCPlusStatus", "BCRCPlusUnavailableReason")
P_ROW = ("outs", "battersFaced", "ERA", "FIP", "runParkIndex", "parkStatus", "missingExposure",
         "BCERAPlus", "BCFIPMinus", "ERAPlusUnavailableReason", "FIPMinusUnavailableReason")


def assemble(year, exposure, hitting, pitching):
    P.validate_exposure(exposure, year)
    exposure_stamp = exposure["generatedAt"]
    report_header(hitting, year, "hitting", exposure_stamp)
    report_header(pitching, year, "pitching", exposure_stamp)
    require(hitting["method"]["minimumIndividualTrackedPACoverage"] == .95
            and hitting["method"]["maximumIndividualExcessPA"] == 1
            and hitting["method"]["maximumIndividualRelativeExcess"] == .02
            and hitting["method"]["minimumEligibleOfficialPACoverage"] == .90,
            "Unexpected batting coverage policy")
    validate_hitting(hitting, exposure["groups"]["hitting"])
    validate_pitching(pitching, exposure["groups"]["pitching"])
    result = {
        "season": year, "generatedAt": now(), "exposureGeneratedAt": exposure_stamp,
        "hittingGeneratedAt": hitting["generatedAt"], "pitchingGeneratedAt": pitching["generatedAt"],
        "sourcePolicies": POLICIES,
        "hitting": {pid: {k: row[k] for k in H_ROW} for pid, row in hitting["players"].items()},
        "pitching": {pid: {k: row[k] for k in P_ROW} for pid, row in pitching["players"].items()},
        "validation": {
            "hitting": {k: hitting[k] for k in H_KEYS},
            "pitching": {k: pitching[k] for k in P_KEYS},
            "factorCoverage": {g: (r["officialTeamTotal"] - sum(r["missingVenueExposure"].values()))
                               / r["officialTeamTotal"] for g, r in exposure["groups"].items()},
        },
    }
    validate_season(result)
    return result


def validate_season(season, year=None):
    require(type(season["season"]) is int and 2024 <= season["season"] <= datetime.now(UTC).year
            and (year is None or season["season"] == year), "Park season identity mismatch")
    require(season["sourcePolicies"] == POLICIES, "Unexpected source policy")
    generated = stamp(season["generatedAt"])
    exposure_time = stamp(season["exposureGeneratedAt"])
    for group in ("hitting", "pitching"):
        require(exposure_time <= stamp(season[group + "GeneratedAt"]) <= generated, "Invalid source chronology")
    h = dict(season["validation"]["hitting"], players=season["hitting"])
    p = dict(season["validation"]["pitching"], players=season["pitching"])
    require(all(set(row) == set(H_ROW) for row in h["players"].values()), "Unexpected batting row fields")
    require(all(set(row) == set(P_ROW) for row in p["players"].values()), "Unexpected pitching row fields")
    validate_hitting(h)
    validate_pitching(p)
    require(h["teamTotals"]["plateAppearances"] == p["teamTotals"]["battersFaced"],
            "Cross-group PA/BF mismatch")
    for group, field in (("hitting", "plateAppearances"), ("pitching", "battersFaced")):
        rows = season[group].values()
        total = sum(r[field] for r in rows)
        missing = sum(r["missingExposure"] or 0 for r in rows)
        same(season["validation"]["factorCoverage"][group], (total - missing) / total, "Factor coverage")


def validate_feed(feed):
    require(feed["schema"] == 1 and feed["policyVersion"] == POLICY
            and feed["sources"] == SOURCES, "Invalid production schema/policy")
    generated = stamp(feed["generatedAt"])
    seasons = feed["seasons"]
    require(isinstance(seasons, dict) and seasons, "No verified park seasons")
    for year, season in seasons.items():
        require(year.isdecimal() and str(int(year)) == year
                and 2024 <= int(year) <= datetime.now(UTC).year, "Invalid season")
        require(stamp(season["generatedAt"]) <= generated, "Invalid season generation")
        validate_season(season, int(year))
    return feed


def read_feed(path):
    return validate_feed(P.read_json(path))


def live_season(year, workers):
    with tempfile.TemporaryDirectory(prefix=f"bc-park-{year}-") as temp:
        d = Path(temp)
        exposure = d / "park-exposure-report.json"
        hitting = d / "park-hitting-review.json"
        pitching = d / "park-pitching-review.json"
        for script, args, timeout in (
            ("analytics-league-exposure.py", ["--season", str(year), "--workers", str(workers),
                                             "--output", str(exposure)], 1800),
            ("analytics-park-hitting.py", ["--season", str(year), "--exposure", str(exposure),
                                          "--output", str(hitting)], 300),
            ("analytics-park-pitching.py", ["--season", str(year), "--exposure", str(exposure),
                                           "--output", str(pitching)], 300),
        ):
            subprocess.run([sys.executable, "-u", str(ROOT / script), *args],
                           cwd=ROOT, timeout=timeout, check=True)
        return assemble(year, P.read_json(exposure), P.read_json(hitting), P.read_json(pitching))


def discover_years():
    today = datetime.now(UTC)
    current = today.year
    # Never silently omit a historical season. Current year may have no
    # playing time yet (offseason). Retry it automatically next refresh.
    years = list(range(2024, current))
    # The regular season never starts before March. In January and February
    # the API may not list the new season at all, so do not depend on it.
    if today.month >= 3 and C.season_data(current) is not None:
        years.append(current)
    require(years, "No season with playing time")
    return years


def refresh(output, previous, mode, requested, force, strict, build, discover=discover_years, bootstrap=False):
    old = None
    if previous and previous.is_file():
        try:
            old = read_feed(previous)
        except (OSError, ValueError, KeyError, TypeError, ArithmeticError) as exc:
            print(f"::warning::Invalid previous park feed: {exc}", flush=True)
            # Do not replace a corrupt backup with an unverifiable partial dataset.
            if (mode in ("lockout", "unknown") and not bootstrap) or requested:
                raise ValueError("No trustworthy previous park feed") from exc
    if bootstrap and old is None and mode in ("lockout", "unknown"):
        # A lockout freezes updates; it must not prevent the first verified
        # build of seasons that have already been completed.
        print(f"PARK ANALYTICS FIRST BUILD: {mode}", flush=True)
        mode = "normal"
    if mode in ("lockout", "unknown"):
        require(old is not None, "Park refresh deferred: no verified backup")
        if output != previous:
            E.atomic_json(output, old)
        print(f"PARK ANALYTICS CACHE HIT: {mode}; network skipped", flush=True)
        return old
    seasons = dict(old["seasons"]) if old else {}
    years = [requested] if requested else []
    errors = []
    if not years:
        try:
            years = discover()
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
            errors.append(f"season discovery: {exc}")
    latest = max(years, default=0)
    fresh = []
    for year in years:
        key = str(year)
        prior = seasons.get(key)
        ttl = LATEST_TTL if year == latest else HISTORICAL_TTL
        if prior and not force and mode != "recovery" and datetime.now(UTC) - stamp(prior["generatedAt"]) < ttl:
            print(f"PARK SEASON CACHE HIT: {year}", flush=True)
            continue
        try:
            candidate = build(year)
            validate_season(candidate, year)
            if prior:
                require(stamp(candidate["generatedAt"]) >= stamp(prior["generatedAt"]), "Regressive park generation")
            seasons[key] = candidate
            fresh.append(key)
            print(f"PARK SEASON VERIFIED: {year}; {candidate['validation']['hitting']['metricCounts']}; "
                  f"{candidate['validation']['pitching']['metricCounts']}", flush=True)
        except (OSError, ValueError, KeyError, TypeError, ArithmeticError, subprocess.SubprocessError) as exc:
            errors.append(f"{year}: {exc}")
            print(f"::warning::PARK SEASON REFRESH FAILED {year}: {exc}", flush=True)
    if errors:
        # Deliberately all-or-nothing: no mixture from a partly failed attempt.
        if strict or old is None:
            raise ValueError("Park refresh failed; no output replaced: " + "; ".join(errors))
        if output != previous:
            E.atomic_json(output, old)
        print("PARK ANALYTICS FALLBACK: last verified dataset", flush=True)
        return old
    require(seasons, "No verified park seasons")
    if old and not fresh:
        if output != previous:
            E.atomic_json(output, old)
        print("PARK ANALYTICS CACHE HIT: all requested seasons", flush=True)
        return old
    result = {"schema": 1, "policyVersion": POLICY, "generatedAt": now(),
              "sources": SOURCES, "seasons": seasons}
    validate_feed(result)
    E.atomic_json(output, result)
    print(f"PASS PARK ANALYTICS INTEGRATION: {len(seasons)} seasons; fresh={fresh}", flush=True)
    return result


def self_test():
    # Fully synthetic, offline two-player league; all 30 factor team IDs.
    factors = {str(i): {"team": team, "runs": 100, "factorPA": 200, "window": 1}
               for i, team in enumerate(sorted(P.TEAMS), 1)}
    player = {"venueWeights": {"1": 100}, "expectedExposure": 100,
              "reconciledExposure": 100, "reconciled": True, "missingVenues": {},
              "missingExposure": 0, "status": "complete", "runIndex": 100}
    def group(field):
        return {"field": field, "errors": {}, "officialPlayers": 2, "positiveExposurePlayers": 2,
                "zeroExposurePlayers": 0, "officialTeamTotal": 200, "officialPlayerTotal": 200,
                "gameLogTotal": 200, "recordsReconciled": 2, "statusCounts": {"complete": 2},
                "missingVenueExposure": {}, "players": {"1": player.copy(), "2": player.copy()}}
    year = 2024
    exposure = {"schema": 1, "season": year, "policyVersion": POLICIES["exposure"],
                "generatedAt": now(), "diagnosticOnly": True, "reconciliationPassed": True,
                "venueFactors": factors, "groups": {"hitting": group("plateAppearances"),
                                                    "pitching": group("battersFaced")}}
    def report(group):
        return {"schema": 1, "season": year, "policyVersion": POLICIES[group],
                "diagnosticOnly": True, "generatedAt": now(), "exposureGeneratedAt": exposure["generatedAt"]}
    ht = {"plateAppearances": 200, "runs": 20}
    h = dict(report("hitting"), teamTotals=ht, playerTotals=ht,
             method={"minimumIndividualTrackedPACoverage": .95, "maximumIndividualExcessPA": 1,
                     "maximumIndividualRelativeExcess": .02, "minimumEligibleOfficialPACoverage": .90},
             **H.calculate_players({1: {"plateAppearances": 100}, 2: {"plateAppearances": 100}},
                                   ht, exposure["groups"]["hitting"], [(1, 100, 5), (2, 99, -5)]))
    stats = {"earnedRuns": 10, "homeRuns": 3, "baseOnBalls": 8, "hitByPitch": 1,
             "strikeOuts": 25, "outs": 75, "battersFaced": 100}
    p = dict(report("pitching"), **P.calculate_players({1: stats, 2: stats},
             {k: 2*v for k, v in stats.items()}, exposure["groups"]["pitching"]))
    season = assemble(year, exposure, h, p)
    def rejects(fn):
        try:
            fn()
        except (ValueError, KeyError):
            return
        raise AssertionError("Invalid candidate accepted")
    import copy
    bad = copy.deepcopy(h); bad["coverageGatePassed"] = False
    rejects(lambda: assemble(year, exposure, bad, p))
    bad = copy.deepcopy(p); bad["players"]["1"]["BCFIPMinus"] += 1
    rejects(lambda: assemble(year, exposure, h, bad))
    bad = copy.deepcopy(h); bad["players"]["1"]["BCRCPlus"] += 1
    rejects(lambda: assemble(year, exposure, bad, p))
    bad = copy.deepcopy(h); bad["exposureGeneratedAt"] = "2024-01-01T00:00:00+00:00"
    rejects(lambda: assemble(year, exposure, bad, p))
    rejects(lambda: validate_season(season, 2025))
    bad = copy.deepcopy(season); del bad["hitting"]["1"]
    rejects(lambda: validate_season(bad))
    print("PASS park integration, mixed generation, invalid metrics and coverage fixtures")
    with tempfile.TemporaryDirectory() as temp:
        path = Path(temp) / "park-adjusted-analytics.json"
        other = Path(temp) / "restored.json"
        def fail(y):
            raise ValueError("simulated upstream outage")
        def should_not_run(*args):
            raise AssertionError("Unexpected network operation")
        refresh(path, None, "normal", None, True, True, lambda y: dict(season, season=y), lambda: [2024, 2025])
        original = path.read_bytes()
        read_feed(path)
        refresh(path, path, "normal", None, False, True, should_not_run, lambda: [2024, 2025])
        assert path.read_bytes() == original
        refresh(other, path, "lockout", None, True, False, should_not_run, should_not_run)
        assert read_feed(other) == read_feed(path)
        refresh(path, path, "unknown", None, True, False, should_not_run, should_not_run)
        assert path.read_bytes() == original
        refresh(path, path, "recovery", None, False, False, lambda y: dict(season, season=y) if y == 2024 else fail(y),
                lambda: [2024, 2025])
        assert path.read_bytes() == original
        rejects(lambda: refresh(path, path, "normal", None, True, True, fail, lambda: [2024, 2025]))
        assert path.read_bytes() == original
        rejects(lambda: refresh(other.with_name("none.json"), None, "lockout", None, False, False, should_not_run))
        rejects(lambda: refresh(other.with_name("none.json"), None, "normal", None, True, False, fail, lambda: [2024]))
        first = Path(temp) / "bootstrap.json"
        refresh(first, first, "lockout", None, False, False, lambda y: dict(season, season=y),
                lambda: [2024, 2025], bootstrap=True)
        seeded = first.read_bytes()
        refresh(first, first, "lockout", None, True, False, should_not_run, should_not_run, bootstrap=True)
        assert first.read_bytes() == seeded
        first.write_text("{broken")
        rejects(lambda: refresh(first, first, "lockout", None, False, False, should_not_run, should_not_run))
        refresh(first, first, "lockout", None, False, False, lambda y: dict(season, season=y),
                lambda: [2024, 2025], bootstrap=True)
        assert set(read_feed(first)["seasons"]) == {"2024", "2025"}
        next_year = min(2026, datetime.now(UTC).year)
        refresh(path, path, "normal", next_year, True, True, lambda y: dict(season, season=y))
        assert set(read_feed(path)["seasons"]) == {"2024", "2025", str(next_year)}
    print("PASS cache TTL, lockout/unknown, recovery fallback, atomic failure and season retention fixtures")
    print("PASS PARK ANALYTICS INTEGRATION FIXTURES", flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--verify-only", type=Path)
    parser.add_argument("--season", default="")
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--output", type=Path, default=Path("park-adjusted-analytics.json"))
    parser.add_argument("--previous", type=Path)
    parser.add_argument("--mode", choices=("normal", "lockout", "unknown", "recovery"), default="unknown")
    parser.add_argument("--force", action="store_true")
    parser.add_argument("--require-fresh", action="store_true", help="Fail if any requested live refresh fails")
    parser.add_argument("--bootstrap", action="store_true",
                        help="Allow the first verified build during a lockout")
    args = parser.parse_args()
    require((E.POLICY, H.POLICY, P.POLICY) == tuple(POLICIES[k] for k in ("exposure", "hitting", "pitching")),
            "Diagnostic policies have changed; review integration before refresh")
    if args.self_test:
        self_test()
        return
    if args.verify_only:
        data = read_feed(args.verify_only)
        print("PASS PARK ANALYTICS FEED:", ", ".join(sorted(data["seasons"])), flush=True)
        return
    require(1 <= args.workers <= 4, "Use between 1 and 4 workers")
    requested = P.resolve_season(args.season) if args.season else None
    refresh(args.output.resolve(), args.previous.resolve() if args.previous else None,
            args.mode, requested, args.force, args.require_fresh,
            lambda y: live_season(y, args.workers), bootstrap=args.bootstrap)


if __name__ == "__main__":
    main()
