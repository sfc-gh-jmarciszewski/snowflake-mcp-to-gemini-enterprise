"""Seeded synthetic live-ops data for Nebula Forge Games. Same seed -> identical files."""
from __future__ import annotations

from datetime import date, timedelta
from pathlib import Path

import numpy as np
import pandas as pd

SEED = 42
N_PLAYERS = 20_000
N_DAYS = 180
LAST_DAY = date(2026, 11, 30)  # fixed so results never depend on today's date
FIRST_DAY = LAST_DAY - timedelta(days=N_DAYS - 1)
N_PURCHASES = 40_000

GAMES = [
    (1, "Starlane Racers", "arcade racing"),
    (2, "Dungeon Bakery", "cozy roguelike"),
    (3, "Orbit Gardens", "space farming sim"),
]
COUNTRIES = ["US", "GB", "DE", "FR", "BR", "JP", "KR", "CA"]
PLATFORMS = ["iOS", "Android", "PC", "Console"]
CHANNELS = ["organic", "influencer", "paid_social", "app_store_feature"]
# Spend multiplier per channel: app_store_feature players spend the most (planted signal 4).
CHANNEL_SPEND = {"organic": 1.0, "influencer": 1.2, "paid_social": 0.9, "app_store_feature": 2.2}

FESTIVAL_DAY = 166  # Dungeon Bakery "Winter Festival": DAU +40% from here (planted signal 1)
FESTIVAL_LIFT = 0.40
PATCH_DAY = 120  # Starlane Racers patch 2.3: Android D7 retention drops (planted signal 2)
CHECK_DAYS = (1, 7, 30)  # retention = a session exactly n days after signup
BASE_RETENTION = {1: 0.45, 7: 0.30, 30: 0.15}
PATCHED_ANDROID_RETENTION = {1: 0.40, 7: 0.18, 30: 0.09}
TINY_COHORT = 6  # Orbit Gardens Console players, below MIN_COHORT = 10 (planted signal 5)

# (game_id, item_name, item_type, price_usd, weight). Neon Wings is the top grosser (signal 3).
ITEMS = [
    (1, "Neon Wings", "cosmetic", 9.99, 3.0),
    (1, "Turbo Boost Pack", "booster", 1.99, 4.0),
    (1, "Chrome Decals", "cosmetic", 2.99, 2.0),
    (1, "Season 4 Pass", "season_pass", 9.99, 0.8),
    (1, "Nitro Refill", "booster", 0.99, 3.0),
    (2, "Frosted Apron", "cosmetic", 4.99, 2.0),
    (2, "Extra Oven Slot", "booster", 2.99, 3.0),
    (2, "Festival Pass", "season_pass", 7.99, 1.2),
    (2, "Sugar Rush Bundle", "booster", 1.49, 3.0),
    (3, "Comet Greenhouse", "cosmetic", 5.99, 1.5),
    (3, "Growth Serum", "booster", 0.99, 4.0),
    (3, "Harvest Season Pass", "season_pass", 8.99, 1.0),
    (3, "Star Seeds", "booster", 1.99, 3.0),
]


def _day(idx) -> np.ndarray:
    return (pd.Timestamp(FIRST_DAY) + pd.to_timedelta(np.asarray(idx), unit="D")).date


def generate(seed: int = SEED) -> dict[str, pd.DataFrame]:
    rng = np.random.default_rng(seed)
    n = N_PLAYERS

    game = rng.choice([1, 2, 3], n, p=[0.38, 0.34, 0.28])
    platform = rng.choice(PLATFORMS, n, p=[0.30, 0.35, 0.22, 0.13])
    og_console = np.flatnonzero((game == 3) & (platform == "Console"))
    platform[og_console[TINY_COHORT:]] = "PC"
    signup = rng.integers(0, N_DAYS, n)
    channel = rng.choice(CHANNELS, n, p=[0.40, 0.20, 0.28, 0.12])

    players = pd.DataFrame({
        "player_id": np.arange(1, n + 1),
        "country": rng.choice(COUNTRIES, n, p=[0.30, 0.10, 0.10, 0.08, 0.12, 0.12, 0.08, 0.10]),
        "platform": platform,
        "signup_date": _day(signup),
        "acquisition_channel": channel,
    })

    patched = (game == 1) & (platform == "Android") & (signup >= PATCH_DAY)
    retained = {}
    for d in CHECK_DAYS:
        p = np.where(patched, PATCHED_ANDROID_RETENTION[d], BASE_RETENTION[d])
        retained[d] = rng.random(n) < p

    # Sessions: signup day, the retention check days the player hit, plus extra play days
    # that never land on a check day (so retention flags stay exact).
    pid_parts, day_parts = [np.arange(n)], [signup]
    for d in CHECK_DAYS:
        pid_parts.append(np.flatnonzero(retained[d]))
        day_parts.append(signup[retained[d]] + d)
    engaged = np.select([retained[30], retained[7], retained[1]], [3, 2, 1], 0)
    lam = np.array([0.5, 4.0, 22.0, 75.0])[engaged]
    horizon = np.array([6, 6, 29, 120])[engaged]
    k = rng.poisson(lam)
    ep = np.repeat(np.arange(n), k)
    offs = 2 + (rng.random(ep.size) * (horizon[ep] - 1)).astype(int)
    keep = ~np.isin(offs, CHECK_DAYS)
    pid_parts.append(ep[keep])
    day_parts.append(signup[ep[keep]] + offs[keep])

    s_pid = np.concatenate(pid_parts)
    s_day = np.concatenate(day_parts)
    ok = s_day < N_DAYS
    sess = pd.DataFrame({"p": s_pid[ok], "day": s_day[ok]}).drop_duplicates()

    # Winter Festival: extra distinct Dungeon Bakery players each day from FESTIVAL_DAY.
    extra = []
    db_idx = np.flatnonzero(game == 2)
    for day in range(FESTIVAL_DAY, N_DAYS):
        active = set(sess.loc[sess.day == day, "p"])
        base = sum(1 for p in active if game[p] == 2)
        pool = db_idx[(signup[db_idx] < day) & ~np.isin(day - signup[db_idx], CHECK_DAYS)]
        pool = pool[~np.isin(pool, list(active))]
        take = min(int(round(base * FESTIVAL_LIFT)), pool.size)
        extra.append(pd.DataFrame({"p": rng.choice(pool, take, replace=False), "day": day}))
    sess = pd.concat([sess, *extra], ignore_index=True).sort_values(["day", "p"], ignore_index=True)

    sp = sess.p.to_numpy()
    sd = sess.day.to_numpy()
    since = sd - signup[sp]
    sessions = pd.DataFrame({
        "session_id": np.arange(1, len(sess) + 1),
        "player_id": sp + 1,
        "game_id": game[sp],
        "session_date": _day(sd),
        "minutes": np.round(rng.gamma(2.0, 12.0, len(sess)) + 2, 1),
        "max_level": np.minimum(1 + since // 2 + rng.integers(0, 3, len(sess)), 100),
    })

    # Store purchases: sampled from sessions, weighted by the player's channel spend.
    w = pd.Series(channel[sp]).map(CHANNEL_SPEND).to_numpy()
    rows = np.sort(rng.choice(len(sess), N_PURCHASES, replace=True, p=w / w.sum()))
    items = pd.DataFrame(ITEMS, columns=["game_id", "item_name", "item_type", "price_usd", "w"])
    pg = game[sp[rows]]
    pick = np.empty(N_PURCHASES, dtype=np.int64)
    for g in (1, 2, 3):
        gi = items.index[items.game_id == g].to_numpy()
        m = pg == g
        gw = items.w.to_numpy()[gi]
        pick[m] = rng.choice(gi, m.sum(), p=gw / gw.sum())
    store_purchases = pd.DataFrame({
        "purchase_id": np.arange(1, N_PURCHASES + 1),
        "player_id": sp[rows] + 1,
        "game_id": pg,
        "purchase_date": _day(sd[rows]),
        "item_name": items.item_name.to_numpy()[pick],
        "item_type": items.item_type.to_numpy()[pick],
        "price_usd": items.price_usd.to_numpy()[pick],
    })

    games = pd.DataFrame(GAMES, columns=["game_id", "game_title", "genre"])
    # Players play one game; keep it on the player row so cohorts are per game.
    players.insert(1, "game_id", game)
    return {"games": games, "players": players, "sessions": sessions, "store_purchases": store_purchases}


def write(out_dir: Path, seed: int = SEED) -> dict[str, pd.DataFrame]:
    out_dir.mkdir(parents=True, exist_ok=True)
    frames = generate(seed)
    for name, df in frames.items():
        df.to_csv(out_dir / f"{name}.csv", index=False)
    return frames


if __name__ == "__main__":
    for name, df in write(Path("data/out")).items():
        print(f"{name}: {len(df):,} rows")
