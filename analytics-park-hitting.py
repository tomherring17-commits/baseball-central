"""Diagnostic Baseball Central run-value-based, park-adjusted batting index.
Uses official MLB league counts, Savant context-neutral batting run value
and the verified actual venue exposure report. Not FanGraphs wRC+.
Never writes production feeds.
"""
import argparse
from collections import Counter
from datetime import datetime, timezone
import importlib.util
import json
import math
from pathlib import Path
from urllib.parse import urlencode

POLICY = "7.5.6j.2.1"
TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
MIN_LEAGUE_COVERAGE_PERCENT = 99
# A shortfall is not a source-identity agreement: mark all partial data
# as estimated. Never impute missing run values. Preserve the stricter
# existing +1 PA discrepancy rule for overcounts.
MIN_PLAYER_TRACKED_PA_PERCENT = 95
HIGH_COVERAGE_PA_PERCENT = 98
MAX_PLAYER_EXCESS_PERCENT = 2
MIN_ELIGIBLE_COVERAGE_PERCENT = 90


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def count(value):
    if type(value) is int:
        n = value
    elif isinstance(value, str) and value.isdecimal():
        n = int(value)
    else:
        raise ValueError(f"Invalid count: {value!r}")
    require(n >= 0, "Negative count")
    return n


def positive(value):
    n = count(value)
    require(n > 0, "Expected positive count")
    return n


def finite(value):
    require(type(value) in (int, float) and math.isfinite(value),
            f"Invalid numeric value: {value!r}")
    return float(value)


def load(name):
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).with_name(name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def aggregate(rows, fields):
    totals = dict.fromkeys(fields, 0)
    for row in rows:
        for field in fields:
            totals[field] += count(row[field])
    return totals


def player_tracking_status(official_pa, tracked_pa):
    if official_pa == 0:
        return "unavailable", "noPlateAppearances"
    if tracked_pa == 0:
        return "unavailable", "missingRunValue"
    diff = tracked_pa - official_pa
    require(diff <= 1, "Run-value PA exceeds official by more than one")
    if diff == 0:
        return "complete", None
    if diff > 0:
        if diff * 100 <= MAX_PLAYER_EXCESS_PERCENT * official_pa:
            return "estimated", None
    elif tracked_pa * 100 >= MIN_PLAYER_TRACKED_PA_PERCENT * official_pa:
        return "estimated", None
    return "unavailable", "insufficientPlayerRunValueCoverage"


def tracking_quality(official_pa, tracked_pa, status):
    if status == "unavailable":
        return "unavailable"
    if status == "complete":
        return "exactPACount"
    if tracked_pa > official_pa:
        return "onePAExcess"
    if tracked_pa * 100 >= HIGH_COVERAGE_PA_PERCENT * official_pa:
        return "estimate98Plus"
    return "estimate95To98"


def raw_index(run_value, pa, baseline, runs_per_pa):
    return finite(100 * (1 + (run_value / positive(pa) - baseline) / runs_per_pa))


def park_adjust(raw, park):
    park = finite(park)
    require(0 < park < 300, "Invalid park factor")
    return finite(raw - (park - 100))


def weighted_mean(pairs):
    pairs = list(pairs)
    total = sum(n for n, _ in pairs)
    return finite(math.fsum(n * v for n, v in pairs) / positive(total))


def calculate_players(official, team_totals, exposure, run_values, *, retain_coverage_review=False):
    official_pa = {}
    for pid, stats in official.items():
        key = str(positive(pid))
        require(key not in official_pa, f"Duplicate official ID {key}")
        official_pa[key] = count(stats["plateAppearances"])
    league_pa = positive(team_totals["plateAppearances"])
    require(sum(official_pa.values()) == league_pa, "Official league PA mismatch")
    require(len(official_pa) == count(exposure["officialPlayers"]) and
            league_pa == count(exposure["officialTeamTotal"]),
            "League player or PA coverage changed since exposure report")
    require({p for p, n in official_pa.items() if n} == set(exposure["players"]),
            "Player PA coverage changed since exposure report")
    for pid, p in exposure["players"].items():
        require(official_pa[pid] == p["expectedExposure"], f"Player {pid}: official PA changed")
    runs_per_pa = positive(team_totals["runs"]) / league_pa

    tracked = {}
    warnings = []
    for pid, pa, rv in run_values:
        pid = str(positive(pid))
        pa = positive(pa)
        require(pid in official_pa, f"Unknown Savant player ID {pid}")
        require(pid not in tracked, f"Duplicate Savant player ID {pid}")
        require(official_pa[pid] > 0, f"Tracked PA with no official PA: {pid}")
        require(pa <= official_pa[pid] + 1, f"Player {pid}: excess tracked PA greater than one")
        if pa > official_pa[pid]:
            warnings.append({"type": "individualPAExcess", "playerID": int(pid),
                             "officialPA": official_pa[pid], "trackedPA": pa})
        tracked[pid] = (pa, finite(rv))
    tracked_total = sum(pa for pa, _ in tracked.values())
    require(MIN_LEAGUE_COVERAGE_PERCENT * league_pa <= 100 * tracked_total <= 100 * league_pa,
            f"League run-value coverage outside policy: {tracked_total}/{league_pa}")
    # Excess PA must not mask missing PA in the official coverage safeguard.
    official_tracked_total = sum(min(official_pa[pid], pa) for pid, (pa, _) in tracked.items())
    require(100 * official_tracked_total >= MIN_LEAGUE_COVERAGE_PERCENT * league_pa,
            f"League official PA coverage outside policy: {official_tracked_total}/{league_pa}")
    # Baseline is based on all tracked Savant PA, including players whose
    # park factors are not available. Never use a zero-value missing row.
    rv_baseline = finite(math.fsum(rv for _, rv in tracked.values()) / tracked_total)
    raw = {pid: raw_index(rv, pa, rv_baseline, runs_per_pa)
           for pid, (pa, rv) in tracked.items()}
    raw_mean = weighted_mean((pa, raw[pid]) for pid, (pa, _) in tracked.items())
    require(math.isclose(raw_mean, 100, rel_tol=0, abs_tol=1e-9),
            "Raw RC normalisation failed")

    records = {}
    statuses, reasons, tracking_statuses = Counter(), Counter(), Counter()
    tracking_qualities = Counter()
    eligible = []
    eligible_official_covered = 0
    loss = Counter({"parkUnavailablePA": 0, "trackingUnavailableWithParkPA": 0,
                    "untrackedEligiblePA": 0})
    park_tracking_overlap = 0
    tracking_loss_reasons = Counter()
    excluded_players = []
    for pid, pa in official_pa.items():
        parkrow = exposure["players"].get(pid)
        park = parkrow["runIndex"] if parkrow else None
        park_status = parkrow["status"] if parkrow else "noExposure"
        n, rv = tracked.get(pid, (0, None))
        tracking, reason = player_tracking_status(pa, n)
        tracking_statuses[tracking] += 1
        quality = tracking_quality(pa, n, tracking)
        tracking_qualities[quality] += 1
        # Account for each missing official PA exactly once, with park
        # availability first. Track intersection separately for diagnosis.
        if pa > 0:
            if park is None:
                loss["parkUnavailablePA"] += pa
                if tracking == "unavailable":
                    park_tracking_overlap += pa
                lost = pa
            elif tracking == "unavailable":
                loss["trackingUnavailableWithParkPA"] += pa
                tracking_loss_reasons[reason] += pa
                lost = pa
            else:
                lost = max(0, pa - n)
                loss["untrackedEligiblePA"] += lost
            if lost:
                excluded_players.append({
                    "playerID": int(pid), "officialPA": pa, "trackedPA": n,
                    "lostEligiblePA": lost, "parkStatus": park_status,
                    "runValueStatus": tracking, "runValueUnavailableReason": reason,
                    "missingParkPA": parkrow["missingExposure"] if parkrow else None,
                    "missingVenues": parkrow.get("missingVenues", {}) if parkrow else {},
                })
        if reason is None and park is None:
            reason = "noParkFactor"
        if reason is not None:
            status = "unavailable"
            provisional = None
            reasons[reason] += 1
        else:
            require(park_status in ("complete", "estimated"), "Invalid available park status")
            status = "estimated" if "estimated" in (park_status, tracking) else "complete"
            provisional = park_adjust(raw[pid], park)
            eligible.append((n, provisional))
            eligible_official_covered += min(pa, n)
        statuses[status] += 1
        records[pid] = {
            "plateAppearances": pa,
            "runValuePA": n if n else None,
            "battingRunValue": rv,
            "runValueStatus": tracking,
            "runValueQuality": quality,
            "runValueCoverage": min(pa, n) / pa if pa else None,
            "runValuePADifference": n - pa if pa else None,
            "runParkIndex": park,
            "parkStatus": park_status,
            "missingExposure": parkrow["missingExposure"] if parkrow else None,
            "unadjustedRCIndex": raw.get(pid) if tracking != "unavailable" else None,
            "provisionalBCRCPlus": provisional,
            "BCRCPlus": None,
            "BCRCPlusStatus": status,
            "BCRCPlusUnavailableReason": reason,
        }
    require(sum(loss.values()) == league_pa - eligible_official_covered,
            "Coverage loss accounting does not reconcile")
    minimum_pa = (MIN_ELIGIBLE_COVERAGE_PERCENT * league_pa + 99) // 100
    coverage_passed = eligible_official_covered >= minimum_pa
    if not retain_coverage_review:
        require(coverage_passed,
                f"Insufficient eligible official PA coverage: {eligible_official_covered}/{league_pa}")
    coverage_breakdown = {
        **dict(loss),
        "parkEligibleOfficialPA": league_pa - loss["parkUnavailablePA"],
        "parkAndTrackingUnavailablePA": park_tracking_overlap,
        "trackingUnavailableWithParkReasonsPA": dict(tracking_loss_reasons),
        "lostEligiblePA": sum(loss.values()),
        "requiredEligiblePA": minimum_pa,
        "shortfallPA": max(0, minimum_pa - eligible_official_covered),
    }
    # A failed league gate does not publish any final BC RC+ values.
    # Preserve the underlying candidate cohort for diagnosis only.
    mean_before = weighted_mean(eligible) if eligible else None
    offset = finite(100 - mean_before) if mean_before is not None else None
    for p in records.values():
        provisional = p.pop("provisionalBCRCPlus")
        if provisional is not None:
            candidate = finite(provisional + offset)
            if coverage_passed:
                p["BCRCPlus"] = candidate
            else:
                p["candidateBCRCPlus"] = candidate
                p["candidateBCRCPlusStatus"] = p["BCRCPlusStatus"]
                p["BCRCPlusStatus"] = "unavailable"
                p["BCRCPlusUnavailableReason"] = "leagueCoverageGateFailed"
        require((p["BCRCPlus"] is None) == (p["BCRCPlusUnavailableReason"] is not None),
                "Inconsistent BC RC availability")
    if eligible:
        field = "BCRCPlus" if coverage_passed else "candidateBCRCPlus"
        mean = weighted_mean((p["runValuePA"], p[field])
                             for p in records.values() if p.get(field) is not None)
        require(math.isclose(mean, 100, rel_tol=0, abs_tol=1e-9),
                "Park-adjusted eligible cohort normalisation failed")
    else:
        mean = None
    final_statuses = Counter(p["BCRCPlusStatus"] for p in records.values())
    final_reasons = Counter(p["BCRCPlusUnavailableReason"] for p in records.values()
                            if p["BCRCPlusUnavailableReason"] is not None)
    excluded_players.sort(key=lambda p: (-p["lostEligiblePA"], p["playerID"]))
    return {
        "coverageGatePassed": coverage_passed,
        "validationStatus": "passed" if coverage_passed else "reviewRequired",
        "coverageBreakdown": coverage_breakdown,
        "excludedPlayers": excluded_players,
        "baseline": {"MLBRunsPerPA": runs_per_pa, "SavantRunValuePerTrackedPA": rv_baseline},
        "coverage": {
            "officialPA": league_pa,
            "trackedPA": tracked_total,
            "leagueRunValueCoverage": tracked_total / league_pa,
            "leagueOfficialPATracked": official_tracked_total,
            "leagueOfficialPACoverage": official_tracked_total / league_pa,
            "eligibleTrackedPA": sum(n for n, _ in eligible),
            "eligibleOfficialPACovered": eligible_official_covered,
            "eligibleOfficialPACoverage": eligible_official_covered / league_pa,
        },
        "normalisation": {"rawWeightedMean": raw_mean,
                          "eligibleMeanBeforeCentering": mean_before,
                          "centerOffset": offset,
                          "eligibleWeightedMean": mean},
        "statusCounts": dict(final_statuses), "runValueStatusCounts": dict(tracking_statuses),
        "runValueQualityCounts": dict(tracking_qualities),
        "candidateStatusCounts": dict(statuses),
        "candidateUnavailableReasons": dict(reasons),
        "metricCounts": {"BCRCPlus": len(official_pa) - final_statuses["unavailable"]},
        "candidateMetricCount": len(eligible),
        "unavailableReasons": dict(final_reasons), "warnings": warnings, "players": records,
    }


def fixtures():
    def expect_error(fn):
        try:
            fn()
        except ValueError:
            return
        raise AssertionError("Expected validation failure")

    assert raw_index(0, 100, 0, .12) == 100
    assert park_adjust(100, 110) == 90
    assert park_adjust(100, 90) == 110
    assert park_adjust(-20, 100) == -20
    expect_error(lambda: park_adjust(100, 0))
    assert player_tracking_status(100, 100) == ("complete", None)
    assert player_tracking_status(100, 98) == ("estimated", None)
    assert player_tracking_status(100, 101) == ("estimated", None)
    assert player_tracking_status(10, 11)[0] == "unavailable"
    assert player_tracking_status(100, 97) == ("estimated", None)
    assert player_tracking_status(100, 95) == ("estimated", None)
    assert player_tracking_status(100, 94)[0] == "unavailable"
    assert player_tracking_status(20, 21)[0] == "unavailable"
    assert player_tracking_status(50, 51) == ("estimated", None)
    assert player_tracking_status(20, 19) == ("estimated", None)
    assert player_tracking_status(19, 18)[0] == "unavailable"
    assert tracking_quality(100, 98, "estimated") == "estimate98Plus"
    assert tracking_quality(100, 95, "estimated") == "estimate95To98"
    assert tracking_quality(100, 101, "estimated") == "onePAExcess"
    assert tracking_quality(100, 100, "complete") == "exactPACount"
    assert player_tracking_status(100, 0)[1] == "missingRunValue"
    assert player_tracking_status(0, 0)[1] == "noPlateAppearances"
    expect_error(lambda: player_tracking_status(100, 102))

    official = {1: {"plateAppearances": 1000}, 2: {"plateAppearances": 1000},
                3: {"plateAppearances": 1000}, 4: {"plateAppearances": 1000},
                5: {"plateAppearances": 30}, 6: {"plateAppearances": 0}}
    def e(pa, park, status, missing=0):
        return {"expectedExposure": pa, "runIndex": park,
                "status": status, "missingExposure": missing}
    exposure = {"officialPlayers": 6, "officialTeamTotal": 4030, "players": {
        "1": e(1000, 100, "complete"), "2": e(1000, 110, "estimated", 10),
        "3": e(1000, 90, "complete"), "4": e(1000, 100, "complete"),
        "5": e(30, None, "unavailable", 30)}}
    team = {"plateAppearances": 4030, "runs": 484}
    values = [(1, 1000, 0), (2, 990, 20), (3, 1000, 20), (4, 1000, -200), (5, 30, 0)]
    result = calculate_players(official, team, exposure, values)
    p = result["players"]
    assert p["1"]["BCRCPlusStatus"] == "complete"
    assert p["2"]["BCRCPlusStatus"] == "estimated"
    assert p["5"]["BCRCPlusUnavailableReason"] == "noParkFactor"
    assert p["6"]["BCRCPlusUnavailableReason"] == "noPlateAppearances"
    assert p["4"]["BCRCPlus"] < 0
    assert p["3"]["BCRCPlus"] > p["2"]["BCRCPlus"]
    assert math.isclose(result["normalisation"]["eligibleWeightedMean"], 100, abs_tol=1e-9)
    assert result["metricCounts"]["BCRCPlus"] == 4
    expect_error(lambda: calculate_players(official, team, exposure, values + [(7, 1, 0)]))
    expect_error(lambda: calculate_players(official, team, exposure, values + [(1, 1, 0)]))
    expect_error(lambda: calculate_players(official, team, exposure, [(1, 1002, 0)] + values[1:]))
    expect_error(lambda: calculate_players(official, team, exposure, values[:-2]))
    expect_error(lambda: calculate_players(official, dict(team, plateAppearances=4031), exposure, values))
    bad_exposure = dict(exposure, players=dict(exposure["players"], **{"4": e(1000, None, "unavailable", 1000)}))
    expect_error(lambda: calculate_players(official, team, bad_exposure, values))
    review = calculate_players(official, team, bad_exposure, values,
                               retain_coverage_review=True)
    assert review["coverageGatePassed"] is False
    assert review["metricCounts"]["BCRCPlus"] == 0
    assert review["candidateMetricCount"] == 3
    assert review["coverageBreakdown"]["parkUnavailablePA"] == 1030
    assert review["coverageBreakdown"]["untrackedEligiblePA"] == 10
    assert review["coverageBreakdown"]["lostEligiblePA"] == 1040
    assert review["coverageBreakdown"]["shortfallPA"] == 637
    assert all(x["BCRCPlus"] is None for x in review["players"].values())
    assert review["players"]["1"]["candidateBCRCPlus"] is not None
    assert review["players"]["4"]["BCRCPlusUnavailableReason"] == "noParkFactor"
    # 95% is eligible but only estimated; 94% is still excluded.
    extended_official = {**official, 7: {"plateAppearances": 100}}
    extended_team = dict(team, plateAppearances=4130)
    extended_exposure = dict(exposure, officialPlayers=7, officialTeamTotal=4130,
                             players={**exposure["players"], "7": e(100, 100, "complete")})
    estimated_review = calculate_players(extended_official, extended_team, extended_exposure,
                                        values + [(7, 95, 3.5)])
    assert estimated_review["players"]["7"]["BCRCPlusStatus"] == "estimated"
    assert estimated_review["players"]["7"]["runValueQuality"] == "estimate95To98"
    assert estimated_review["players"]["7"]["runValueCoverage"] == .95
    assert estimated_review["players"]["7"]["runValuePADifference"] == -5
    assert estimated_review["players"]["7"]["battingRunValue"] == 3.5
    tracking_review = calculate_players(extended_official, extended_team, extended_exposure,
                                       values + [(7, 94, 3.5)], retain_coverage_review=True)
    assert tracking_review["coverageBreakdown"]["trackingUnavailableWithParkPA"] == 100
    assert tracking_review["coverageBreakdown"]["trackingUnavailableWithParkReasonsPA"] == {
        "insufficientPlayerRunValueCoverage": 100}
    assert tracking_review["coverageBreakdown"]["parkUnavailablePA"] == 30
    assert tracking_review["players"]["7"]["BCRCPlus"] is None
    # A raw league count of 99% can hide one excess PA. The capped
    # official coverage gate must still reject this.
    cap_official = {1: {"plateAppearances": 50}, 2: {"plateAppearances": 50}}
    cap_team = {"plateAppearances": 100, "runs": 12}
    cap_exposure = {"officialPlayers": 2, "officialTeamTotal": 100, "players": {
        "1": e(50, 100, "complete"), "2": e(50, 100, "complete")}}
    expect_error(lambda: calculate_players(cap_official, cap_team, cap_exposure,
                                            [(1, 51, 0), (2, 48, 0)]))
    print("PASS 95% shortfall, unchanged PA excess and capped coverage fixtures", flush=True)
    assert result["coverageGatePassed"] is True
    print("PASS coverage breakdown and failed-cohort review fixtures", flush=True)
    print("PASS park-adjusted batting calculation fixtures", flush=True)
    print("PASS tracking coverage, missing factors, negative index and normalisation fixtures", flush=True)
    print("PASS player/team reconciliation and coverage guards", flush=True)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--season", default="")
    p.add_argument("--resolve-season", action="store_true")
    p.add_argument("--self-test", action="store_true")
    p.add_argument("--verify-exposure-only", action="store_true")
    p.add_argument("--exposure", default="park-exposure-report.json")
    p.add_argument("--output", default="park-hitting-review.json")
    args = p.parse_args()
    if args.resolve_season:
        print(load("analytics-park-pitching").resolve_season(args.season))
        return
    fixtures()
    if args.self_test:
        return
    shared = load("analytics-park-pitching")
    report = shared.read_json(args.exposure)
    year = shared.resolve_season(args.season or str(report["season"]))
    shared.validate_exposure(report, year)
    if args.verify_exposure_only:
        print("PASS EXPOSURE INPUT", year, flush=True)
        return
    require(Path(args.output).name == "park-hitting-review.json",
            "Diagnostic output filename must be park-hitting-review.json")
    exp = load("analytics-league-exposure")
    api = load("analytics-constants")
    publisher = load("publish-analytics")
    woba = load("analytics-woba-test")
    rc = load("analytics-rc-test")
    fetch = exp.RateLimitedFetch(api.fetch)
    blocks = fetch("teams/stats", stats="season", group="hitting",
                   season=year, sportIds=1, gameType="R")["stats"]
    teams = [r for b in blocks for r in b["splits"]]
    require(len(teams) == 30 and {positive(r["team"]["id"]) for r in teams} == TEAMS,
            "Incomplete official hitting team coverage")
    team_totals = aggregate((r["stat"] for r in teams), api.H)
    official = publisher.collect(fetch, year, "hitting")
    player_totals = aggregate(official.values(), api.H)
    require(player_totals == team_totals,
            f"Hitting player/team totals differ: {publisher.reconcile(official, team_totals, api.H)}")
    query = urlencode(dict(year=year, team="", leverage="Neutral", group="Batter",
                           type="All", sub_type="null", min=1, csv="true"))
    rows, excluded = rc.parse(woba.fetch(
        "https://baseballsavant.mlb.com/leaderboard/swing-take?" + query), year)
    result = calculate_players(official, team_totals, report["groups"]["hitting"], rows,
                               retain_coverage_review=True)
    payload = {
        "schema": 1, "policyVersion": POLICY, "diagnosticRevision": "coverage-policy-2",
        "season": year, "diagnosticOnly": True,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "exposureGeneratedAt": report["generatedAt"],
        "teamTotals": team_totals, "playerTotals": player_totals, "excludedZeroTrackedPA": excluded,
        "method": {
            "raw": "100 * (1 + (player RV / tracked PA - league RV / tracked PA) / MLB runs per PA)",
            "park": "actual venue PA-weighted Savant run factors; existing verified exposure policy",
            "provisional": "raw index minus (runParkIndex - 100)",
            "BCRCPlus": "provisional plus centering offset; eligible tracked-PA-weighted mean = 100",
            "note": "BC run-value-based estimate; not official FanGraphs wRC+",
            "minimumLeagueRunValueCoverage": MIN_LEAGUE_COVERAGE_PERCENT / 100,
            "minimumIndividualTrackedPACoverage": MIN_PLAYER_TRACKED_PA_PERCENT / 100,
            "highCoverageEstimateThreshold": HIGH_COVERAGE_PA_PERCENT / 100,
            "maximumIndividualExcessPA": 1,
            "maximumIndividualRelativeExcess": MAX_PLAYER_EXCESS_PERCENT / 100,
            "incompleteTracking": "estimated from actual tracked PA only; missing events are not imputed",
            "minimumEligibleOfficialPACoverage": MIN_ELIGIBLE_COVERAGE_PERCENT / 100,
        }, **result,
    }
    exp.atomic_json(args.output, payload)
    for title, key in (("LEAGUE BASELINE", "baseline"), ("RUN VALUE COVERAGE", "coverage"),
                       ("COVERAGE BREAKDOWN", "coverageBreakdown"),
                       ("RC NORMALISATION (CANDIDATE COHORT)", "normalisation"), ("AVAILABLE METRICS", "metricCounts"),
                       ("PLAYER STATUSES", "statusCounts"), ("RUN VALUE QUALITY", "runValueQualityCounts"),
                       ("UNAVAILABLE REASONS", "unavailableReasons"),
                       ("BATTING WARNINGS", "warnings")):
        print(title + ":", json.dumps(result[key]), flush=True)
    for pid in ("592450", "665742", "660271", "605141", "665489"):
        if pid in result["players"]:
            print(f"SAMPLE {year} {pid}: {json.dumps(result['players'][pid])}", flush=True)
    print("TOP COVERAGE LOSSES:", json.dumps(result["excludedPlayers"][:15]), flush=True)
    print("CANDIDATE PLAYER COUNTS:", json.dumps(result["candidateStatusCounts"]), flush=True)
    if not result["coverageGatePassed"]:
        print("REVIEW REQUIRED — league coverage gate retained; "
              "no final BC RC+ values; diagnostic report saved", flush=True)
        raise SystemExit(1)
    print(f"PASS BC PARK-ADJUSTED HITTING: {year}; {len(official)} players", flush=True)


if __name__ == "__main__":
    main()
