# -*- coding: utf-8 -*-
"""1.6 读路径补齐：GET 记录接口按成员过滤（Phase 3.2 切换器的后端依赖）

member_id 参数语义（统一，不传 = 现状不过滤，旧 App 零影响）：
- member_id=<成员id> → 只返回该成员的记录
- member_id=0        → 只返回本人记录（member_id 为空，A8 兼容）
- 不传               → 不过滤（现状行为）
- 串号/停用 → 400（对齐写路径语义）

覆盖：food 记录列表 / food 每日汇总 / water 记录列表 / water 每日汇总
"""
import pytest
from datetime import date, datetime

from shared.models.food_models import FoodRecord, NutritionDetail
from shared.models.water_models import WaterIntakeRecord


@pytest.fixture
def member_records(db_session, family_user, family):
    """4 条食物记录 + 3 条饮水记录：本人/奶奶/爸爸/停用奶奶 各一批

    返回 dict 方便按对象取记录。
    """
    today = date.today()
    grandma = family["members"][0]
    dad = family["members"][1]

    def _food(name, member_id=None, calories=100):
        r = FoodRecord(
            user_id=family_user.id,
            record_date=today,
            record_time=datetime.combine(today, datetime.min.time().replace(hour=12)),
            meal_type=1,
            food_name=name,
            recording_method=1,
            analysis_status=3,
            member_id=member_id,
            attributed_by="manual" if member_id else None,
        )
        db_session.add(r)
        db_session.flush()
        db_session.add(NutritionDetail(food_record_id=r.id, calories=calories, protein=5, fat=5, carbohydrates=10))
        db_session.flush()
        return r

    def _water(ml, member_id=None):
        w = WaterIntakeRecord(
            user_id=family_user.id,
            amount_ml=ml,
            record_time=datetime.combine(today, datetime.min.time().replace(hour=10)),
            member_id=member_id,
        )
        db_session.add(w)
        db_session.flush()
        return w

    data = {
        "grandma": family["members"][0],
        "dad": dad,
        "food_self": _food("本人餐", None, 200),
        "food_grandma": _food("奶奶餐", grandma.id, 300),
        "food_dad": _food("爸爸餐", dad.id, 400),
        "water_self": _water(250, None),
        "water_grandma": _water(500, grandma.id),
    }
    db_session.commit()
    return data


def _get(client, token, path, member_id=None):
    headers = {"Authorization": f"Bearer {token}"}
    params = {} if member_id is None else {"member_id": member_id}
    return client.get(path, headers=headers, params=params)


# ============================================================
# food 记录列表
# ============================================================

def test_food_records_filter_by_member_with_token(client, user_token, member_records):
    """member_id=奶奶 → 只含奶奶记录，不含本人/爸爸"""
    resp = _get(client, user_token, "/api/foods/records", member_records["grandma"].id)
    assert resp.status_code == 200
    body = resp.json()
    assert body["success"] is True
    records = body["data"]["records"] if isinstance(body["data"], dict) else body["data"]
    names = [r["food_name"] for r in records]
    assert "奶奶餐" in names
    assert "本人餐" not in names and "爸爸餐" not in names
    assert all(r["member_id"] == member_records["grandma"].id for r in records)


def test_food_records_filter_self(client, user_token, member_records):
    """member_id=0 → 只返回本人记录（member_id 为空，A8 兼容）"""
    resp = _get(client, user_token, "/api/foods/records", 0)
    assert resp.status_code == 200
    records = resp.json()["data"]
    records = records["records"] if isinstance(records, dict) else records
    names = [r["food_name"] for r in records]
    assert "本人餐" in names
    assert "奶奶餐" not in names and "爸爸餐" not in names


def test_food_records_no_filter_returns_all(client, user_token, member_records):
    """不传 member_id → 返回全部（现状行为不变，旧 App 零影响）"""
    resp = _get(client, user_token, "/api/foods/records")
    assert resp.status_code == 200
    records = resp.json()["data"]
    records = records["records"] if isinstance(records, dict) else records
    names = {r["food_name"] for r in records}
    assert {"本人餐", "奶奶餐", "爸爸餐"} <= names


def test_food_records_reject_foreign_member(client, user_token, member_records):
    """member_id=别家成员 → 400 安全拒绝"""
    resp = _get(client, user_token, "/api/foods/records", 999999)
    assert resp.status_code == 400


def test_food_records_reject_inactive_member(client, user_token, db_session, family_user, family, member_records):
    """member_id=已停用成员 → 400"""
    grandma = family["members"][0]
    grandma.is_active = False
    db_session.commit()
    resp = _get(client, user_token, "/api/foods/records", grandma.id)
    assert resp.status_code == 400


# ============================================================
# food 每日汇总（member 维度实时聚合，不走 user 级汇总表/缓存）
# ============================================================

def test_food_daily_summary_by_member(client, user_token, member_records):
    """member_id=奶奶 → 汇总只算奶奶记录（热量 300）"""
    grandma_id = member_records["grandma"].id
    today = date.today().isoformat()
    resp = _get(client, user_token, f"/api/foods/daily-summary/{today}", grandma_id)
    assert resp.status_code == 200
    data = resp.json()["data"]
    assert float(data["total_calories"]) == pytest.approx(300)


def test_food_daily_summary_self(client, user_token, member_records):
    """member_id=0 → 汇总只算本人记录（热量 200）"""
    today = date.today().isoformat()
    resp = _get(client, user_token, f"/api/foods/daily-summary/{today}", 0)
    assert resp.status_code == 200
    data = resp.json()["data"]
    assert float(data["total_calories"]) == pytest.approx(200)


def test_food_daily_summary_no_filter_uses_all(client, user_token, member_records):
    """不传 member_id → 汇总含全部记录（900 = 200+300+400）"""
    today = date.today().isoformat()
    resp = _get(client, user_token, f"/api/foods/daily-summary/{today}")
    assert resp.status_code == 200
    data = resp.json()["data"]
    assert float(data["total_calories"]) == pytest.approx(900)


# ============================================================
# water 记录列表 / 每日汇总
# ============================================================

def test_water_records_filter_by_member(client, user_token, member_records):
    """member_id=奶奶 → 只返回奶奶饮水记录"""
    resp = _get(client, user_token, "/api/water/records", member_records["grandma"].id)
    assert resp.status_code == 200
    records = resp.json()["data"]
    assert len(records) == 1
    assert records[0]["member_id"] == member_records["grandma"].id
    assert records[0]["amount_ml"] == 500


def test_water_records_filter_self(client, user_token, member_records):
    """member_id=0 → 只返回本人饮水记录"""
    resp = _get(client, user_token, "/api/water/records", 0)
    assert resp.status_code == 200
    records = resp.json()["data"]
    assert len(records) == 1
    assert records[0]["amount_ml"] == 250


def test_water_records_reject_foreign_member(client, user_token, member_records):
    """member_id=串号 → 400"""
    resp = _get(client, user_token, "/api/water/records", 999999)
    assert resp.status_code == 400


def test_water_daily_summary_by_member(client, user_token, member_records):
    """water 每日汇总 member_id=奶奶 → 只算奶奶（500ml）"""
    grandma_id = member_records["grandma"].id
    today = date.today().isoformat()
    resp = _get(client, user_token, f"/api/water/daily-summary/{today}", grandma_id)
    assert resp.status_code == 200
    data = resp.json()["data"]
    assert data["total_intake_ml"] == 500


def test_water_daily_summary_self(client, user_token, member_records):
    """water 每日汇总 member_id=0 → 只算本人（250ml）"""
    today = date.today().isoformat()
    resp = _get(client, user_token, f"/api/water/daily-summary/{today}", 0)
    assert resp.status_code == 200
    data = resp.json()["data"]
    assert data["total_intake_ml"] == 250
