"""Local-only checks on the generator (no Snowflake needed)."""
import pandas as pd

from demo.generate import FESTIVAL_DAY, LAST_DAY, N_DAYS, N_PLAYERS, N_PURCHASES, PATCH_DAY, generate

F = generate()


def _dau(game_id, first, last):
    s = F["sessions"]
    s = s[s.game_id == game_id]
    idx = (pd.to_datetime(s.session_date) - pd.Timestamp(LAST_DAY)).dt.days + N_DAYS - 1
    s = s[(idx >= first) & (idx <= last)]
    return s.groupby("session_date").player_id.nunique().sum() / (last - first + 1)


def _d7(game_id, platform, after):
    p = F["players"]
    sd = pd.to_datetime(p.signup_date)
    cutoff = pd.Timestamp(LAST_DAY) - pd.Timedelta(days=7)
    start = pd.Timestamp(LAST_DAY) - pd.Timedelta(days=N_DAYS - 1 - after)
    c = p[(p.game_id == game_id) & (p.platform == platform) & (sd >= start) & (sd <= cutoff)]
    s = F["sessions"]
    hit = s.merge(c[["player_id", "signup_date"]], on="player_id")
    hit = hit[pd.to_datetime(hit.session_date) - pd.to_datetime(hit.signup_date) == pd.Timedelta(days=7)]
    return hit.player_id.nunique() / len(c), len(c)


def test_shapes():
    assert len(F["games"]) == 3
    assert len(F["players"]) == N_PLAYERS
    assert len(F["store_purchases"]) == N_PURCHASES
    assert 200_000 < len(F["sessions"]) < 400_000
    assert F["sessions"].session_date.max() == LAST_DAY
    assert F["sessions"].session_date.nunique() == N_DAYS
    for df in F.values():
        assert all(c == c.lower() for c in df.columns)


def test_deterministic():
    g = generate()
    for k in F:
        pd.testing.assert_frame_equal(F[k], g[k])


def test_festival_lift():
    last, prior = (N_DAYS - 14, N_DAYS - 1), (N_DAYS - 28, N_DAYS - 15)
    assert FESTIVAL_DAY <= last[0]
    assert _dau(2, *last) > _dau(2, *prior) * 1.3
    for g in (1, 3):
        assert _dau(g, *last) < _dau(g, *prior) * 1.15


def test_android_retention_drop_after_patch():
    before, _ = _d7(1, "Android", 0)
    after, n = _d7(1, "Android", PATCH_DAY)
    ios_after, _ = _d7(1, "iOS", PATCH_DAY)
    assert n >= 200
    assert 0.14 < after < 0.22
    assert ios_after > 0.25 and before > 0.22


def test_neon_wings_top_grosser():
    sp = F["store_purchases"]
    rev = sp[sp.game_id == 1].groupby("item_name").price_usd.sum()
    assert rev.idxmax() == "Neon Wings"


def test_app_store_feature_highest_revenue_per_new_player():
    p, sp = F["players"], F["store_purchases"]
    rev = sp.merge(p, on="player_id").groupby("acquisition_channel").price_usd.sum()
    per = rev / p.groupby("acquisition_channel").size()
    assert per.idxmax() == "app_store_feature"


def test_tiny_console_cohort():
    p = F["players"]
    assert 0 < ((p.game_id == 3) & (p.platform == "Console")).sum() < 10
