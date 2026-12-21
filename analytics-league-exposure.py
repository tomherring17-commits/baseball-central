"""Phase 7.5.6i.2: diagnostic league-wide venue exposure reconciliation.

No production files are written. Uses official MLB regular-season player totals,
game logs and schedule venue IDs; prefers Savant three-year venue factors and
falls back to same-season factors. Missing factors are neutral estimates only
when at most 2% of a reconciled player's exposure is missing.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timezone
import importlib.util
import json
import math
import os
from pathlib import Path
import random
import tempfile
import threading
import time
from urllib.error import HTTPError, URLError


TEAMS = set(range(108, 122)) | set(range(133, 148)) | {158}
FIELDS = {"hitting": "plateAppearances", "pitching": "battersFaced"}
POLICY = "7.5.6i.2"


def load(name):
    spec = importlib.util.spec_from_file_location(
        name, Path(__file__).with_name(name + ".py")
    )
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def count(value):
    if type(value) is int:
        n = value
    elif isinstance(value, str) and value.isdecimal():
        n = int(value)
    else:
        raise ValueError(f"Invalid integer count: {value!r}")
    if n < 0:
        raise ValueError(f"Negative count: {n}")
