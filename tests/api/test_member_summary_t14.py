# -*- coding: utf-8 -*-
"""T14 成员级汇总与周报测试（契约 PRD F6）

验收规矩：
- 今日汇总、周报按成员拆分，家庭整体视图保留不替换
- member_id 为空的记录 = 账号本人行（A8 兼容语义）
- 停用成员不进成员行（不可新增归属），但其历史记录仍计入家庭整体（F1 历史保留）
- 达标口径与 M4 周报一致：热量 ±20%、饮水足量；周报指出"谁的哪项不达标"
- 聚合走 group by（P95 ≤800ms），不逐成员查询
"""
import uuid
from datetime import date, datetime, timedelta

import pytest
from decimal import Decimal

from shared.models.food_models import FoodRecord, NutritionDetail
from shared.models.water_models import WaterIntakeRecord


def _auth(token):
    return {"Authorization": f"Bearer {token}"}


def _add_food(db, user_id, member_id, day, calories, protein=0.0, sodium=0.0):
    rec = FoodRecord(
        user_id=user_id, record_date=day, record_time=datetime.combine(day, datetime.min.time()),
        meal_type=1, food_name=f"测试食物{calories}", recording_method=1, analysis_status=3,
        member_id=member_id, client_uuid=str(uuid.uuid4()),
    )
    db.add(rec)
    db.flush()
    db.add(NutritionDetail(
        food_record_id=rec.id, calories=Decimal(str(calories)),
        protein=Decimal(str(protein)), sodium=Decimal(str(sodium)),
        confidence_score=0.8, analysis_method="food_database",
    ))
    db.commit()
    return rec


def _add_water(db, user_id, member_id, day, ml):
    rec = WaterIntakeRecord(
        user_id=user_id, amount_ml=ml,
        record_time=datetime.combine(day, datetime.min.time().replace(hour=12)),
        member_id=member_id, client_uuid=str(uuid.uuid4()),
    )
    db.add(rec)
    db.commit()
    return rec


def _member_rows(data):
    return {m["display_name"]: m for m in data["members"]}


@pytest.fixture
def member_ids(family):
    m = {name: obj.id for name, obj in zip(["奶奶", "爸爸", "小宝"], family["members"])}
    return m


# ------------------------------------------------------------
# 今日汇总（/api/family/members/daily-summary）
# ------------------------------------------------------------

def test_daily_summary_splits_by_member(family, family_user, user_token, client, db_session, member_ids):
    """奶奶/爸爸/本人各有记录 → 成员行数值各自正确（不合并）"""
    today = date.today()
    _add_food(db_session, family_user.id, member_ids["奶奶"], today, 500, 30)
    _add_food(db_session, family_user.id, member_ids["爸爸"], today, 800, 20)
    _add_food(db_session, family_user.id, None, today, 300, 10)
    _add_water(db_session, family_user.id, member_ids["奶奶"], today, 1500)

    r = client.get("/api/family/members/daily-summary", headers=_auth(user_token)).json()
    assert r["success"] is True
    rows = _member_rows(r["data"])

    assert rows["奶奶"]["calories"] == 500 and rows["奶奶"]["protein"] == 30
    assert rows["奶奶"]["water_ml"] == 1500
    assert rows["爸爸"]["calories"] == 800 and rows["爸爸"]["water_ml"] == 0
    assert rows[family_user.username]["calories"] == 300  # member_id 空 = 本人行
    assert rows[family_user.username]["member_id"] is None


def test_daily_summary_keeps_family_total(family, family_user, user_token, client, db_session, member_ids):
    """家庭整体视图保留：family 合计 = 各成员之和"""
    today = date.today()
    _add_food(db_session, family_user.id, member_ids["奶奶"], today, 500)
    _add_food(db_session, family_user.id, member_ids["爸爸"], today, 800)
    _add_food(db_session, family_user.id, None, today, 300)
    _add_water(db_session, family_user.id, member_ids["奶奶"], today, 1500)

    r = client.get("/api/family/members/daily-summary", headers=_auth(user_token)).json()
    fam = r["data"]["family"]
    assert fam["calories"] == 1600
    assert fam["water_ml"] == 1500


def test_daily_summary_inactive_member_hidden_but_counted(
    family, family_user, user_token, client, db_session, member_ids
):
    """停用成员不进成员行，但其当日记录计入家庭整体（F1 历史保留）"""
    today = date.today()
    family["members"][2].is_active = False
    db_session.commit()
    _add_food(db_session, family_user.id, member_ids["小宝"], today, 400)
    _add_food(db_session, family_user.id, member_ids["奶奶"], today, 500)

    r = client.get("/api/family/members/daily-summary", headers=_auth(user_token)).json()
    rows = _member_rows(r["data"])
    assert "小宝" not in rows
    assert r["data"]["family"]["calories"] == 900  # 历史不丢


def test_daily_summary_empty_day_zero_values(family, user_token, client, db_session, member_ids):
    """无记录日 → 各成员 0 值而非缺行"""
    r = client.get("/api/family/members/daily-summary", headers=_auth(user_token)).json()
    rows = _member_rows(r["data"])
    assert len(rows) == 4  # 本人 + 3 启用成员
    assert all(m["calories"] == 0 and m["water_ml"] == 0 for m in rows.values())


def test_daily_summary_carries_targets(family, user_token, client, db_session, member_ids):
    """成员行带达标口径所需目标（热量/饮水），供 App 渲染进度"""
    r = client.get("/api/family/members/daily-summary", headers=_auth(user_token)).json()
    rows = _member_rows(r["data"])
    for m in rows.values():
        assert "target_calories" in m and "water_goal_ml" in m
        assert "calorie_on_target" in m and "water_on_target" in m


# ------------------------------------------------------------
# 家庭周报（/api/family/members/weekly-report）
# ------------------------------------------------------------

def test_weekly_report_splits_by_member_with_goal_days(
    family, family_user, user_token, client, db_session, member_ids
):
    """周报按成员拆分：达标天数按 0.8~1.2 目标热量 / 饮水足量计算"""
    monday = date.today() - timedelta(days=date.today().weekday())
    # 奶奶：5 天热量 1800（目标 2000 → 0.9 倍达标），饮水每天 2200（默认目标 2000 → 达标）
    for i in range(5):
        _add_food(db_session, family_user.id, member_ids["奶奶"], monday + timedelta(days=i), 1800)
        _add_water(db_session, family_user.id, member_ids["奶奶"], monday + timedelta(days=i), 2200)
    # 爸爸：1 天热量 500（不达标）、饮水 500（不达标）
    _add_food(db_session, family_user.id, member_ids["爸爸"], monday, 500)
    _add_water(db_session, family_user.id, member_ids["爸爸"], monday, 500)

    r = client.get("/api/family/members/weekly-report", headers=_auth(user_token)).json()
    assert r["success"] is True
    data = r["data"]
    rows = _member_rows(data)

    assert rows["奶奶"]["calorie_goal_days"] == 5
    assert rows["奶奶"]["water_goal_days"] == 5
    assert rows["爸爸"]["calorie_goal_days"] == 0
    assert rows["爸爸"]["water_goal_days"] == 0
    # 周范围正确
    assert data["week_start"] == monday.isoformat()
    assert data["week_end"] == (monday + timedelta(days=6)).isoformat()


def test_weekly_report_indicates_who_fails(family, family_user, user_token, client, db_session, member_ids):
    """周报指出"谁的哪项不达标"（PRD F6）；无记录的成员不做评判"""
    monday = date.today() - timedelta(days=date.today().weekday())
    _add_food(db_session, family_user.id, member_ids["爸爸"], monday, 1800)  # 热量达标
    _add_water(db_session, family_user.id, member_ids["爸爸"], monday, 500)   # 饮水不足

    r = client.get("/api/family/members/weekly-report", headers=_auth(user_token)).json()
    rows = _member_rows(r["data"])
    dad = rows["爸爸"]
    assert any("饮水" in s for s in dad["shortfalls"])
    assert any("热量" in s for s in dad["shortfalls"])
    grandma = rows["奶奶"]
    assert grandma["shortfalls"] == []  # 本周无记录 → 不评判


def test_weekly_report_family_total_kept(family, family_user, user_token, client, db_session, member_ids):
    """家庭整体视图保留不替换：周合计与均值"""
    monday = date.today() - timedelta(days=date.today().weekday())
    _add_food(db_session, family_user.id, member_ids["奶奶"], monday, 1000)
    _add_food(db_session, family_user.id, member_ids["爸爸"], monday + timedelta(days=1), 2000)

    r = client.get("/api/family/members/weekly-report", headers=_auth(user_token)).json()
    fam = r["data"]["family"]
    assert fam["total_calories"] == 3000
    assert fam["avg_daily_calories"] == pytest.approx(3000 / 7, rel=0.01)
